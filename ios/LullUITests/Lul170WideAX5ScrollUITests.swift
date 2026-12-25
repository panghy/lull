import XCTest

/// LUL-170: iPad landscape Home right-column (`homeScroll`) scroll reachability at default, AX3, and AX5.
/// Runs on both iPad Pro 13" landscape and iPad mini landscape; skips cleanly on compact iPhone simulators.
final class Lul170WideAX5ScrollUITests: XCTestCase {
    private static let defaultCategory = "UICTContentSizeCategoryL"
    private static let ax3Category = "UICTContentSizeCategoryAccessibilityXL"
    private static let ax5Category = "UICTContentSizeCategoryAccessibilityXXXL"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    @MainActor private func launchLandscape(category: String, extra: [String: String] = [:]) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad landscape only")
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", category]
        app.launchEnvironment = [
            "LULL_MOCK": "1",
            "LULL_NOW": "2026-12-08T14:10",
            "LULL_UITEST_NO_ANIM": "1",
        ].merging(extra) { $1 }
        app.launch()
        XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 8), "iPad rotated to landscape")
        app.windows.firstMatch.waitForSettledFrame()
        return app
    }

    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor @discardableResult private func scrollUntilReachable(
        _ scroll: XCUIElement,
        target: XCUIElement,
        window: CGRect,
        maxSwipes: Int = 16
    ) -> Int {
        var swipes = 0
        for _ in 0..<maxSwipes {
            if target.exists {
                let raw = target.frame
                if !raw.isEmpty && raw.maxY <= window.maxY + 1 && raw.minY >= scroll.frame.minY - 1 {
                    let settled = target.waitForSettledFrame(interval: 0.15, timeout: 1.5)
                    if !settled.isEmpty && settled.maxY <= window.maxY + 1 && settled.minY >= scroll.frame.minY - 1 && target.isHittable {
                        return swipes
                    }
                }
            }
            scroll.swipeUp()
            swipes += 1
        }
        return swipes
    }

    /// Default text size: status card and Asleep / Feeding stay pinned at the top of the right column while `homeScroll` reaches "Woke up".
    @MainActor func testWideLandscapeDefaultScrollsToLastTimelineRowWithPinnedStatus() throws {
        let app = try launchLandscape(category: Self.defaultCategory)
        defer { XCUIDevice.shared.orientation = .portrait }
        defer { app.terminate() }

        let scroll = el(app, "homeScroll")
        let asleep = app.buttons["btn.asleep"]
        let feeding = app.buttons["btn.feeding"]
        let wake = el(app, "timeline.wake")

        XCTAssertTrue(scroll.waitForExistence(timeout: 10), "homeScroll exists")
        XCTAssertTrue(asleep.waitForExistence(timeout: 8), "Asleep button exists")
        XCTAssertTrue(feeding.waitForExistence(timeout: 8), "Feeding button exists")

        let window = app.windows.firstMatch.frame
        let asleepBefore = asleep.waitForSettledFrame()
        let feedingBefore = feeding.waitForSettledFrame()
        let scrollBefore = scroll.waitForSettledFrame()

        XCTAssertLessThanOrEqual(
            asleepBefore.maxY,
            scrollBefore.minY + 2,
            "At default text size, Asleep (\(asleepBefore)) must stay pinned above homeScroll (\(scrollBefore))"
        )
        XCTAssertLessThanOrEqual(
            feedingBefore.maxY,
            scrollBefore.minY + 2,
            "At default text size, Feeding (\(feedingBefore)) must stay pinned above homeScroll (\(scrollBefore))"
        )

        let swipes = scrollUntilReachable(scroll, target: wake, window: window, maxSwipes: 6)
        if swipes == 0 {
            // Exercise a scroll gesture even when the default timeline already fits, confirming status buttons remain pinned.
            scroll.swipeUp()
        }
        let asleepAfter = asleep.waitForSettledFrame()
        let feedingAfter = feeding.waitForSettledFrame()
        let wakeFrame = wake.waitForSettledFrame()

        XCTAssertEqual(asleepAfter.minY, asleepBefore.minY, accuracy: 2, "Asleep stays pinned while scrolling homeScroll")
        XCTAssertEqual(feedingAfter.minY, feedingBefore.minY, accuracy: 2, "Feeding stays pinned while scrolling homeScroll")
        XCTAssertTrue(wake.waitForExistence(timeout: 5), "last timeline row (Woke up) exists")
        XCTAssertTrue(wake.label.contains("Woke up"), "expected Woke up row, got \(wake.label)")
        XCTAssertTrue(wake.isHittable, "Woke up row must be hittable")
        XCTAssertLessThanOrEqual(wakeFrame.maxY, window.maxY + 1, "Woke up (\(wakeFrame)) ends within window (\(window))")
    }

    /// AX3: status card and action buttons live inside `homeScroll`, scroll upward with content, and the last timeline row ("Woke up") is reachable.
    @MainActor func testWideLandscapeAX3ScrollsStatusAndReachesLastTimelineRow() throws {
        let app = try launchLandscape(category: Self.ax3Category)
        defer { XCUIDevice.shared.orientation = .portrait }
        defer { app.terminate() }

        let scroll = el(app, "homeScroll")
        let asleep = app.buttons["btn.asleep"]
        let wake = el(app, "timeline.wake")

        XCTAssertTrue(scroll.waitForExistence(timeout: 10), "homeScroll exists")
        XCTAssertTrue(asleep.waitForExistence(timeout: 8), "Asleep button exists")

        let window = app.windows.firstMatch.frame
        let scrollBefore = scroll.waitForSettledFrame()
        let asleepBefore = asleep.waitForSettledFrame()

        XCTAssertGreaterThanOrEqual(
            asleepBefore.minY,
            scrollBefore.minY - 2,
            "At AX3, Asleep (\(asleepBefore)) must live inside homeScroll (\(scrollBefore))"
        )

        scrollUntilReachable(scroll, target: wake, window: window, maxSwipes: 14)

        let asleepMovedUp = !asleep.exists || asleep.frame.isEmpty || asleep.frame.maxY <= scroll.frame.minY + 1 || asleep.frame.minY < asleepBefore.minY - 20
        XCTAssertTrue(asleepMovedUp, "At AX3, Asleep must scroll upward with content (before=\(asleepBefore), after=\(asleep.exists ? "\(asleep.frame)" : "offscreen"))")

        XCTAssertTrue(wake.waitForExistence(timeout: 5), "last timeline row (Woke up) exists at AX3")
        XCTAssertTrue(wake.label.contains("Woke up"), "expected Woke up row, got \(wake.label)")
        XCTAssertTrue(wake.isHittable, "Woke up row must be hittable at AX3 (frame=\(wake.frame), window=\(window))")
        XCTAssertLessThanOrEqual(wake.frame.maxY, window.maxY + 1, "Woke up (\(wake.frame)) must sit above window bottom (\(window.maxY))")
        XCTAssertGreaterThanOrEqual(wake.frame.minY, scrollBefore.minY - 1, "Woke up (\(wake.frame)) must sit inside homeScroll top (\(scrollBefore.minY))")
    }

    /// AX5: works on both iPad Pro 13" landscape and iPad mini landscape — status scrolls inside `homeScroll`, "Woke up" and "Nap 1" reach the visible window cleanly and are interactive.
    @MainActor func testWideLandscapeAX5ScrollsStatusAndReachesLastTimelineRow() throws {
        let app = try launchLandscape(category: Self.ax5Category)
        defer { XCUIDevice.shared.orientation = .portrait }
        defer { app.terminate() }

        let scroll = el(app, "homeScroll")
        let asleep = app.buttons["btn.asleep"]
        let wake = el(app, "timeline.wake")
        let nap1 = el(app, "timeline.sleep-seed-nap0")

        XCTAssertTrue(scroll.waitForExistence(timeout: 10), "homeScroll identifier intact at AX5")
        XCTAssertTrue(asleep.waitForExistence(timeout: 8), "Asleep button exists at AX5")

        let window = app.windows.firstMatch.frame
        let scrollBefore = scroll.waitForSettledFrame()
        let asleepBefore = asleep.waitForSettledFrame()

        XCTAssertGreaterThanOrEqual(
            asleepBefore.minY,
            scrollBefore.minY - 2,
            "At AX5, Asleep (\(asleepBefore)) must live inside homeScroll (\(scrollBefore))"
        )
        XCTAssertLessThanOrEqual(
            scrollBefore.maxY,
            window.maxY + 1,
            "At AX5, homeScroll (\(scrollBefore)) must end at or above window bottom (\(window.maxY))"
        )

        scrollUntilReachable(scroll, target: wake, window: window, maxSwipes: 18)

        let asleepMovedUp = !asleep.exists || asleep.frame.isEmpty || asleep.frame.maxY <= scroll.frame.minY + 1 || asleep.frame.minY < asleepBefore.minY - 20
        XCTAssertTrue(asleepMovedUp, "At AX5, Asleep must scroll upward with content (before=\(asleepBefore), after=\(asleep.exists ? "\(asleep.frame)" : "offscreen"))")

        XCTAssertTrue(wake.waitForExistence(timeout: 5), "last timeline row (Woke up) exists at AX5")
        XCTAssertTrue(wake.label.contains("Woke up"), "expected Woke up row, got \(wake.label)")
        XCTAssertTrue(wake.isHittable, "Woke up row must be hittable at AX5 (frame=\(wake.frame), window=\(window))")
        XCTAssertLessThanOrEqual(wake.frame.maxY, window.maxY + 1, "Woke up (\(wake.frame)) must end above window bottom (\(window.maxY))")
        XCTAssertGreaterThanOrEqual(wake.frame.minY, scrollBefore.minY - 1, "Woke up (\(wake.frame)) must sit below homeScroll top (\(scrollBefore.minY))")

        // Also confirm the tappable row immediately above Woke up ("Nap 1") is reachable and not blocked by the bottom edge.
        XCTAssertTrue(nap1.waitForExistence(timeout: 3), "Nap 1 row exists at AX5")
        XCTAssertTrue(nap1.isHittable, "Nap 1 row must be hittable at AX5 (frame=\(nap1.frame), window=\(window))")
        XCTAssertLessThanOrEqual(nap1.frame.maxY, window.maxY + 1, "Nap 1 (\(nap1.frame)) ends above window bottom (\(window.maxY))")
        nap1.tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 6), "Tapping Nap 1 at the bottom of homeScroll opens its editor unobstructed")
    }
}
