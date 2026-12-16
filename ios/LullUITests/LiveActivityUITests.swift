import XCTest

/// The real Live Activity, end to end on the simulator: a breast feed started in the app shows its card in the Dynamic Island and on the
/// Lock Screen. Opt-in (`TEST_RUNNER_LULL_LA_SHOTS=<dir>`): it saves the screenshots there for review.
final class LiveActivityUITests: XCTestCase {
    @MainActor func testABreastFeedShowsItsCardOnTheIslandAndTheLockScreen() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_LA_SHOTS"] else { throw XCTSkip("LULL_LA_SHOTS is not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let app = XCUIApplication()
        // the real clock: the card's timers run on it
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_BABIES": "2"]
        app.launch()
        let feeding = app.buttons["btn.feeding"]
        XCTAssertTrue(feeding.waitForExistence(timeout: 15))
        feeding.tap()
        let left = app.buttons["side.left"]
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        left.tap()
        sleep(3)
        try save(XCUIScreen.main.screenshot(), "\(dir)/e2e-app.png")
        XCUIDevice.shared.press(.home)
        sleep(3)
        try save(XCUIScreen.main.screenshot(), "\(dir)/e2e-island.png")
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(4)
        try save(XCUIScreen.main.screenshot(), "\(dir)/e2e-lock.png")
    }

    private func save(_ shot: XCUIScreenshot, _ path: String) throws {
        try shot.pngRepresentation.write(to: URL(fileURLWithPath: path))
        let a = XCTAttachment(screenshot: shot); a.lifetime = .keepAlways; add(a)
    }
}
