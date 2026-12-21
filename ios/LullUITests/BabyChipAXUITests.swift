import XCTest

/// LUL-98: Home at the largest text size (AX5). The Asleep and Feeding buttons can be reached by scrolling Home's page, on any phone (run
/// on the iPhone SE, 3rd generation, and the iPhone 17). With LULL_SHOT_DIR set (TEST_RUNNER_LULL_SHOT_DIR), it also saves Home's top at
/// AX5 and at the default size, named "<LULL_SHOT_TAG>-<device>-<size>.png".
final class BabyChipAXUITests: LullUITestCase {
    static let ax5 = "UICTContentSizeCategoryAccessibilityXXXL"
    static let standard = "UICTContentSizeCategoryL"

    @MainActor func launch(category: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", category]
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"]
        app.launch()
        return app
    }

    /// Scrolls Home's page up, a short drag at a time, until `id` is hittable (at most `tries` drags). True if it got there.
    @MainActor func scrollTo(_ app: XCUIApplication, _ id: String, tries: Int = 14) -> Bool {
        let el = app.buttons[id].firstMatch
        let scroll = app.descendants(matching: .any)["homeScroll"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10), "homeScroll")
        for _ in 0..<tries {
            if el.exists && el.isHittable { return true }
            let from = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -180)))
            usleep(400_000)
        }
        return el.exists && el.isHittable
    }

    @MainActor func reachable(_ id: String) {
        let app = launch(category: Self.ax5)
        XCTAssertTrue(app.buttons["babyChip"].firstMatch.waitForExistence(timeout: 10), "Home is up")
        let ok = scrollTo(app, id)
        let el = app.buttons[id].firstMatch
        print("LUL-98 reach: \(UIDevice.current.name) AX5 \(id) exists=\(el.exists) hittable=\(el.exists && el.isHittable) frame=\(el.exists ? el.frame : .zero) window=\(app.windows.firstMatch.frame)")
        XCTAssertTrue(ok, "\(id) can be reached by scrolling Home at AX5 on \(UIDevice.current.name)")
        if ok {
            let w = app.windows.firstMatch.frame
            XCTAssertTrue(w.contains(CGPoint(x: el.frame.midX, y: el.frame.midY)), "\(id)'s centre \(el.frame) is on the screen \(w)")
        }
    }

    @MainActor func testAsleepCanBeReachedByScrollingAtAX5() { reachable("btn.asleep") }
    @MainActor func testFeedingCanBeReachedByScrollingAtAX5() { reachable("btn.feeding") }

    @MainActor func testShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tag = env["LULL_SHOT_TAG"] ?? "shot"
        let device = UIDevice.current.name.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        for (size, category) in [("ax5", Self.ax5), ("default", Self.standard)] {
            let app = launch(category: category)
            XCTAssertTrue(app.buttons["babyChip"].firstMatch.waitForExistence(timeout: 10))
            sleep(2)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(device)-\(size).png"))
            app.terminate()
        }
    }
}
