import XCTest

/// LUL-98: Home at the largest text size (AX5). The Asleep and Feeding buttons can be reached by scrolling Home's page, on any phone (run
/// on the iPhone SE, 3rd generation, and the iPhone 17). With LULL_SHOT_DIR set (TEST_RUNNER_LULL_SHOT_DIR), it also saves Home's top at
/// AX5 and at the default size, named "<LULL_SHOT_TAG>-<device>-<size>.png", and History's top after it ("...-history-<size>.png").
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

    /// The simulator's name ("iPhone SE (3rd generation)"), from the simulator's environment: UIDevice.current.name can be the generic
    /// "iPhone" (iOS 16 on), so two runs on two simulators could write the same file.
    static var deviceName: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name }

    /// Scrolls Home's page up, a slow swipe at a time, until `id` is hittable (at most `tries` swipes). True if it got there.
    /// A slow swipe, not a press-and-drag: a 0.05 s press could land on a button and open it, and a fixed sleep raced the scroll's
    /// deceleration (LUL-98 review). After each swipe it waits for the element rather than sleeping.
    @MainActor func scrollTo(_ app: XCUIApplication, _ id: String, tries: Int = 14) -> Bool {
        let el = app.buttons[id].firstMatch
        let scroll = app.descendants(matching: .any)["homeScroll"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10), "homeScroll")
        for _ in 0..<tries {
            if el.exists && el.isHittable { return true }
            scroll.swipeUp(velocity: .slow)
            if el.waitForExistence(timeout: 1) && el.isHittable { return true }
        }
        return el.exists && el.isHittable
    }

    @MainActor func reachable(_ id: String) {
        let app = launch(category: Self.ax5)
        XCTAssertTrue(app.buttons["babyChip"].firstMatch.waitForExistence(timeout: 10), "Home is up")
        let ok = scrollTo(app, id)
        let el = app.buttons[id].firstMatch
        print("LUL-98 reach: \(Self.deviceName) AX5 \(id) exists=\(el.exists) hittable=\(el.exists && el.isHittable) frame=\(el.exists ? el.frame : .zero) window=\(app.windows.firstMatch.frame)")
        XCTAssertTrue(ok, "\(id) can be reached by scrolling Home at AX5 on \(Self.deviceName)")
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
        let device = Self.deviceName.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        for (size, category) in [("ax5", Self.ax5), ("default", Self.standard)] {
            let app = launch(category: category)
            XCTAssertTrue(app.buttons["babyChip"].firstMatch.waitForExistence(timeout: 10))
            sleep(2)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(device)-\(size).png"))
            // History's bar: its chip beside the inline title (LUL-98 r1)
            let history = app.buttons["tab.history"].firstMatch
            if history.waitForExistence(timeout: 5) && history.isHittable {
                history.tap()
                XCTAssertTrue(app.buttons["babyChip"].firstMatch.waitForExistence(timeout: 10), "History's chip")
                sleep(2)
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(device)-history-\(size).png"))
            }
            app.terminate()
        }
    }
}
