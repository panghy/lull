import XCTest

/// Tapping Home while Home shows sends it back to the ring: from the day's feed or the Stats page on the iPhone's pager, and to the top of the
/// one-column page beside the rail. Coming to Home from another tab keeps the page it was on.
final class HomeRetapUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func waitForLabel(_ e: XCUIElement, _ label: String, timeout: TimeInterval = 5) -> Bool {
        let p = NSPredicate(format: "label == %@", label)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: timeout) == .completed
    }

    @MainActor func testTappingHomeAgainGoesBackToTheRing() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPhone's pager")
        let app = launch()
        let dots = el(app, "pageDots"), home = app.buttons["tab.home"]
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10))
        XCTAssertEqual(dots.label, "Page 2 of 3, the ring")
        // the feed, then Home again: the ring
        app.swipeLeft()
        XCTAssertTrue(waitForLabel(dots, "Page 3 of 3, today's feed"), dots.label)
        home.tap()
        XCTAssertTrue(waitForLabel(dots, "Page 2 of 3, the ring"), "back on the ring: \(dots.label)")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 3) && app.buttons["btn.asleep"].isHittable)
        // Stats, then Home again: the ring
        app.swipeRight()
        XCTAssertTrue(waitForLabel(dots, "Page 1 of 3, stats"), dots.label)
        home.tap()
        XCTAssertTrue(waitForLabel(dots, "Page 2 of 3, the ring"), "back on the ring: \(dots.label)")
        // from another tab, Home only comes back: the feed stays
        app.swipeLeft()
        XCTAssertTrue(waitForLabel(dots, "Page 3 of 3, today's feed"), dots.label)
        app.buttons["tab.chat"].tap()
        XCTAssertTrue(app.textFields["chatInput"].waitForExistence(timeout: 5))
        home.tap()
        XCTAssertTrue(dots.waitForExistence(timeout: 5))
        dots.waitForSettledFrame(interval: 0.25)
        XCTAssertEqual(dots.label, "Page 3 of 3, today's feed", "coming back from Chat keeps the feed")
    }

    /// Beside the rail in one column (the unfolded Duo in portrait): Home tapped again scrolls back up to the ring.
    @MainActor func testTappingHomeAgainBesideTheRailScrollsToTheRing() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a Duo-sized window on the iPad simulator")
        XCUIDevice.shared.orientation = .portrait
        let app = launch(["LULL_WINDOW": "669x951"])
        let ring = el(app, "dayRing"), scroll = el(app, "homeScroll")
        XCTAssertTrue(ring.waitForExistence(timeout: 10))
        let top = scroll.frame.minY, start = ring.frame.minY
        // the demo day's page is short (it scrolls about 320 pt): far enough that the ring's top is well off the page
        for _ in 0..<4 { scroll.swipeUp() }
        XCTAssertLessThan(ring.frame.minY, start - 100, "scrolled up: the ring from \(start) to \(ring.frame.minY)")
        XCTAssertLessThan(ring.frame.minY, top, "its top is above the page's top")
        app.buttons["tab.home"].tap()
        app.waitUntil(timeout: 3) { ring.exists && ring.frame.minY >= top - 1 }
        XCTAssertTrue(ring.waitForExistence(timeout: 3))
        ring.waitForSettledFrame()
        XCTAssertGreaterThanOrEqual(ring.frame.minY, top - 1, "back at the top: the ring \(ring.frame), the page's top \(top)")
        XCTAssertLessThan(ring.frame.maxY, scroll.frame.maxY, "the whole ring on screen")
    }
}
