import XCTest

/// Home on the phone: a page that does not fit says there is more below.
final class HomeFitUITests: XCTestCase {
    /// Fallback screenshot if no explicit shot was taken, or the screen the test failed on (LUL-80).
    override func tearDown() {
        nonisolated(unsafe) let test = self   // tearDown runs on the main thread (assumeIsolated checks it); XCTestCase is not Sendable
        MainActor.assumeIsolated { test.keepLayoutShotUnlessSkipped() }
        super.tearDown()
    }

    @MainActor func launch(now: String = "2026-12-08T14:10", category: String? = nil) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "the phone layout")
        let app = XCUIApplication()
        if let category { app.launchArguments = ["-UIPreferredContentSizeCategoryName", category] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1"]
        app.launch()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 20))
        app.buttons["btn.asleep"].waitForSettledFrame()
        el(app, "dayRing").waitForSettledFrame()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    // The ring's centring with no zone bar is HomeLayoutTests.testTheRingIsCentredWhenThereIsNoZoneBar (LUL-84 step 6a): rendered, no launch.

    /// Large text with the zone bar showing: the page does not fit, so a chevron says there is more below, and the first scroll dismisses it.
    /// (The 210° dome is short enough that large text with no zone bar now fits.)
    @MainActor func testLargeTextShowsTheMoreBelowHintAndTheFirstScrollDismissesIt() throws {
        let app = try launch(now: "2026-12-08T14:50", category: "UICTContentSizeCategoryAccessibilityL")
        let hint = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'homeMoreBelow' OR label == 'More below'")).firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 8), "more below than fits")
        XCTAssertGreaterThanOrEqual(hint.frame.height, 43.5, "a 44 pt tap target: \(hint.frame)")
        XCTAssertGreaterThanOrEqual(hint.frame.width, 43.5)
        XCTAssertLessThanOrEqual(hint.frame.maxY, el(app, "homeScroll").frame.maxY + 0.5, "in the page's foot, above the pinned buttons")
        keepLayoutShot("more below hint")
        el(app, "homeScroll").swipeUp()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: hint)
        waitForExpectations(timeout: 5)
        keepLayoutShot("after scroll")
    }

    /// Screenshots (LULL_SHOT_DIR, LULL_SHOT_TAG); skipped otherwise.
    @MainActor func testShots() throws {
        let env = ProcessInfo.processInfo.environment
        let shotDir = env["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let tag = env["LULL_SHOT_TAG"] ?? "dev"
        try FileManager.default.createDirectory(atPath: shotDir!, withIntermediateDirectories: true)
        for (name, now, cat) in [("1-nobar", "2026-12-08T14:10", nil), ("2-bar", "2026-12-08T14:50", nil),
                                 ("3-xxxl", "2026-12-08T14:10", "UICTContentSizeCategoryAccessibilityL")] as [(String, String, String?)] {
            let app = try launch(now: now, category: cat)
            sleep(1)
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shotDir!)/\(tag)-\(name).png"))
            app.terminate()
        }
    }
}
