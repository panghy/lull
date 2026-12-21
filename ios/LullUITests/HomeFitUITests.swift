import XCTest

/// Home on the phone: the ring is centred in the page when there is no zone bar, and a page that does not fit says there is more below.
final class HomeFitUITests: XCTestCase {
    /// The screen each layout test ended on, kept in the result bundle for the design review (LUL-80).
    override func tearDown() {
        nonisolated(unsafe) let test = self   // tearDown runs on the main thread (assumeIsolated checks it); XCTestCase is not Sendable
        MainActor.assumeIsolated { test.keepLayoutShotUnlessSkipped() }
        super.tearDown()
    }

    @MainActor func launch(now: String = "2026-12-08T14:10", category: String? = nil) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "the phone layout")
        let app = XCUIApplication()
        if let category { app.launchArguments = ["-UIPreferredContentSizeCategoryName", category] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now]
        app.launch()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 20))
        sleep(2)
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// With no zone bar the leftover space is split evenly above and below the ring (the scroll area's own 6 pt above and 18 pt fade below
    /// account for the difference between the gaps).
    @MainActor func testTheRingIsCentredWhenThereIsNoZoneBar() throws {
        let app = try launch()
        let scroll = el(app, "homeScroll"), ring = el(app, "dayRing")
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        let above = ring.frame.minY - scroll.frame.minY, below = scroll.frame.maxY - ring.frame.maxY
        XCTAssertLessThanOrEqual(abs(above - below), 30, "gaps above \(above) and below \(below)")
        XCTAssertGreaterThan(below, 0)
    }

    /// Large text with the zone bar showing: the page does not fit, so a chevron says there is more below, and the first scroll dismisses it.
    /// (The 210° dome is short enough that large text with no zone bar now fits.)
    @MainActor func testLargeTextShowsTheMoreBelowHintAndTheFirstScrollDismissesIt() throws {
        let app = try launch(now: "2026-12-08T14:50", category: "UICTContentSizeCategoryAccessibilityL")
        let hint = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'homeMoreBelow' OR label == 'More below'")).firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 8), "more below than fits")
        XCTAssertGreaterThanOrEqual(hint.frame.height, 43.5, "a 44 pt tap target: \(hint.frame)")
        XCTAssertGreaterThanOrEqual(hint.frame.width, 43.5)
        XCTAssertLessThanOrEqual(hint.frame.maxY, el(app, "homeScroll").frame.maxY + 0.5, "in the page's foot, above the pinned buttons")
        el(app, "homeScroll").swipeUp()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: hint)
        waitForExpectations(timeout: 5)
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
