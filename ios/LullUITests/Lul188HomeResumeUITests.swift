import XCTest

/// LUL-188: verifies compact Home survives background -> foreground resume cycles at default text
/// and AX5 without blowing the main-thread stack, keeping the ring, pinned controls, and timeline
/// pager alive and interactive. Also provides opt-in P&D visual verification screenshots (`testShots`)
/// across iPhone (ring, feed, stats, AX5) and iPad (wide landscape, rail portrait).
final class Lul188HomeResumeUITests: LullUITestCase {
    private static let ax5Category = "UICTContentSizeCategoryAccessibilityXXXL"

    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor private func launchApp(
        now: String = "2026-12-08T14:40",
        extra: [String: String] = [:],
        size: String? = nil
    ) -> XCUIApplication {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }

    @MainActor private func assertResumeKeepsHomeAliveAndInteractive(size: String?) {
        let app = launchApp(now: "2026-12-08T14:40", size: size)
        defer { app.terminate() }

        let ring = el(app, "dayRing")
        let asleep = app.buttons["btn.asleep"]
        let feeding = app.buttons["btn.feeding"]

        XCTAssertTrue(ring.waitForExistence(timeout: 10), "dayRing exists before backgrounding")
        XCTAssertTrue(asleep.waitForExistence(timeout: 8), "Asleep button exists before backgrounding")
        XCTAssertTrue(feeding.waitForExistence(timeout: 8), "Feeding button exists before backgrounding")
        XCTAssertEqual(app.state, .runningForeground)

        // Two background -> foreground resume cycles exercising scenePhase(.background -> .active) re-layout.
        for cycle in 1...2 {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(
                app.wait(for: .runningBackground, timeout: 6),
                "cycle \(cycle): app entered background cleanly"
            )
            app.activate()
            XCTAssertTrue(
                app.wait(for: .runningForeground, timeout: 8),
                "cycle \(cycle): app resumed to foreground without crashing"
            )
            XCTAssertTrue(ring.waitForExistence(timeout: 8), "cycle \(cycle): dayRing intact after resume")
            XCTAssertTrue(asleep.waitForExistence(timeout: 8), "cycle \(cycle): Asleep button intact after resume")
            XCTAssertTrue(waitHittable(asleep, timeout: 5), "cycle \(cycle): Asleep button hittable after resume")
        }

        // Verify horizontal pager to Today timeline and back to ring stays responsive after resume.
        app.swipeLeft()
        let timeline = el(app, "todayTimeline")
        XCTAssertTrue(timeline.waitForExistence(timeout: 6), "Today timeline page reachable after resume")
        XCTAssertTrue(waitHittable(timeline, timeout: 5), "Today timeline page hittable after resume")

        app.swipeRight()
        XCTAssertTrue(ring.waitForExistence(timeout: 6), "ring page reachable after swiping back")
        XCTAssertTrue(waitHittable(asleep, timeout: 5), "Asleep button hittable after swiping back")

        // Verify pinned action still opens its sheet cleanly.
        asleep.tap()
        XCTAssertTrue(app.buttons["confirm.asleep"].waitForExistence(timeout: 8), "Asleep sheet opens after resume")
        closeCard(app)
    }

    // MARK: 1. Background/foreground resume guards (compact iPhone)

    @MainActor func testCompactHomeSurvivesBackgroundForegroundResume() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "compact phone Home")
        assertResumeKeepsHomeAliveAndInteractive(size: nil)
    }

    @MainActor func testCompactHomeAX5SurvivesBackgroundForegroundResume() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "compact phone Home")
        assertResumeKeepsHomeAliveAndInteractive(size: Self.ax5Category)
    }

    // MARK: 2. Opt-in P&D before/after visual verification shots (LULL_SHOT_DIR)

    @MainActor func testShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        func shot(_ app: XCUIApplication, _ name: String) {
            usleep(600_000)
            let png = (UIDevice.current.userInterfaceIdiom == .pad ? XCUIScreen.main.screenshot() : app.screenshot()).pngRepresentation
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }

        if UIDevice.current.userInterfaceIdiom == .pad {
            defer { XCUIDevice.shared.orientation = .portrait }

            // 5. iPad landscape wide layout
            XCUIDevice.shared.orientation = .landscapeLeft
            var app = XCUIApplication()
            app.launchEnvironment = [
                "LULL_MOCK": "1",
                "LULL_NOW": "2026-12-08T14:40",
                "LULL_UITEST_NO_ANIM": "1",
                "LULL_SCREENSHOT": "1",
            ]
            app.launch()
            XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 8), "iPad rotated to landscape")
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10), "dayRing visible in wide layout")
            XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 8), "timeline visible in wide layout")
            app.windows.firstMatch.waitForSettledFrame()
            shot(app, "5-ipad-wide")
            app.terminate()

            // 6. iPad portrait rail layout
            XCUIDevice.shared.orientation = .portrait
            app = XCUIApplication()
            app.launchEnvironment = [
                "LULL_MOCK": "1",
                "LULL_NOW": "2026-12-08T14:40",
                "LULL_UITEST_NO_ANIM": "1",
                "LULL_SCREENSHOT": "1",
            ]
            app.launch()
            XCTAssertTrue(app.waitForOrientation(landscape: false, timeout: 8), "iPad rotated to portrait")
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10), "dayRing visible in rail layout")
            XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 8), "Asleep button visible in rail layout")
            app.windows.firstMatch.waitForSettledFrame()
            shot(app, "6-ipad-rail")
            app.terminate()
        } else {
            // 1–3. iPhone default text: ring + pinned, feed page, stats page
            var app = launchApp(
                now: "2026-12-08T14:40",
                extra: [
                    "LULL_SCREENSHOT": "1",
                    "LULL_STATS_HISTORY": "40",
                    "LULL_STATS_RESET": "1",
                ]
            )
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10), "dayRing visible")
            XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 8), "Asleep button visible")
            shot(app, "1-phone-ring-default")

            app.swipeLeft()
            XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 6), "feed page visible")
            XCTAssertTrue(waitHittable(el(app, "todayTimeline"), timeout: 5), "feed page hittable")
            shot(app, "2-phone-feed-default")

            app.swipeRight()
            XCTAssertTrue(waitHittable(app.buttons["btn.asleep"], timeout: 5), "returned to ring page")
            app.swipeRight()
            XCTAssertTrue(el(app, "statsView").waitForExistence(timeout: 6), "stats page visible")
            XCTAssertTrue(waitHittable(el(app, "stats.sleep.average"), timeout: 5), "stats page hittable")
            shot(app, "3-phone-stats-default")
            app.terminate()

            // 4. iPhone AX5: ring + pinned
            app = launchApp(
                now: "2026-12-08T14:40",
                extra: ["LULL_SCREENSHOT": "1"],
                size: Self.ax5Category
            )
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10), "dayRing visible at AX5")
            XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 8), "Asleep button visible at AX5")
            shot(app, "4-phone-ring-ax5")
            app.terminate()
        }
    }
}
