import XCTest

/// Run on an iPad simulator (skipped on iPhone): the layout follows the window.
final class IPadUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10"].merging(extra) { $1 }
        app.launch()
        return app
    }

    @MainActor func testLandscapeHasARailAndTheRingBesideTheStatusAndButtons() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        let home = app.buttons["tab.home"]
        XCTAssertTrue(home.waitForExistence(timeout: 8))
        for id in ["tab.home", "tab.chat", "tab.history", "tab.settings", "logButton"] { XCTAssertTrue(app.buttons[id].exists, id) }
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 5))
        let asleep = app.buttons["btn.asleep"]
        XCTAssertTrue(asleep.exists)
        XCTAssertGreaterThan(asleep.frame.minX, ring.frame.maxX - 40, "the buttons are in the column to the right of the ring")
        XCTAssertGreaterThan(ring.frame.minX, home.frame.maxX - 1, "the ring is beside the rail, not under it")
        // the rail works
        app.buttons["tab.chat"].tap()
        XCTAssertTrue(app.textFields["chatInput"].waitForExistence(timeout: 5) || app.textViews["chatInput"].waitForExistence(timeout: 2))
        app.buttons["tab.home"].tap()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
    }

    @MainActor func testPortraitKeepsTheFloatingBarAndAWiderRing() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch()
        XCTAssertTrue(app.buttons["logButton"].waitForExistence(timeout: 8))
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(ring.frame.width, 450, "a bigger ring than the phone's 380")
        XCTAssertLessThanOrEqual(ring.frame.width, 620.5)
        let bar = app.buttons["tab.home"]
        XCTAssertLessThan(bar.frame.minY, app.frame.maxY)
        XCTAssertGreaterThan(bar.frame.minY, app.frame.height * 0.7, "the bar floats at the bottom, no rail")
        XCTAssertTrue(app.buttons["btn.asleep"].isHittable || app.buttons["btn.asleep"].exists)
    }

    /// The baby's name chip is at the top left of the Home column in both orientations, and switching shows the toast with Undo.
    @MainActor func testTheBabyChipSwitchesInLandscapeAndPortrait() throws {
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let app = try launch(["LULL_BABIES": "2"])
            let chip = app.buttons["babyChip"]
            XCTAssertTrue(chip.waitForExistence(timeout: 10), "\(orientation.rawValue)")
            XCTAssertEqual(chip.label, "Theo")
            let ring = app.descendants(matching: .any)["dayRing"].firstMatch
            XCTAssertTrue(ring.waitForExistence(timeout: 5))
            XCTAssertLessThan(chip.frame.maxY, ring.frame.minY + 40, "the chip is above the ring")
            XCTAssertLessThan(chip.frame.minX, ring.frame.midX, "on the left of the Home column")
            if orientation == .landscapeLeft {
                XCTAssertGreaterThan(chip.frame.minX, app.buttons["tab.home"].frame.maxX - 1, "beside the rail, not under it")
            }
            chip.tap()
            let mia = app.buttons["switchTo.Mia"]
            XCTAssertTrue(mia.waitForExistence(timeout: 5))
            mia.tap()
            XCTAssertTrue(app.staticTexts["babyToast"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["babyToastUndo"].isHittable)
            app.buttons["babyToastUndo"].tap()
            XCTAssertEqual(app.buttons["babyChip"].label, "Theo")
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
