import XCTest

/// The narrow undo capsule: "Diaper saved · Undo" and "Now showing Mia · Undo" are one hugging glass capsule (44 pt, at most 360 pt) in the
/// chip's row: to the right of the chip on the iPhone, centred over the ring column on the iPad and the unfolded Duo, and just below the chip
/// row, centred, when it does not fit beside it (a large text size).
final class UndoCapsuleUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:], size: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_BABIES": "2"].merging(extra) { $1 }
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func tap(_ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 8), "\(id) exists", file: file, line: line)
        e.tap()
    }
    @MainActor func logDiaper(_ app: XCUIApplication) {
        tap(app, "logButton"); tap(app, "tile.diaper"); tap(app, "diaper.dirty")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
    }
    @MainActor func switchToMia(_ app: XCUIApplication) {
        tap(app, "babyChip"); tap(app, "switchTo.Mia")
        XCTAssertTrue(app.staticTexts["babyToast"].waitForExistence(timeout: 5))
    }
    @MainActor func shot(_ app: XCUIApplication, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"], !dir.isEmpty else { return }
        let tag = ProcessInfo.processInfo.environment["LULL_SHOT_TAG"] ?? "shot"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(name).png"))
    }

    /// The capsule over the night sky, Home's darkest background (P&D's check of the iOS 27 darker glass, LUL-62): a shot only, with
    /// LULL_SHOT_DIR; skipped otherwise.
    @MainActor func testShotTheCapsuleOverTheNightSky() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        let app = launch(["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])   // the night sky
        logDiaper(app)
        XCTAssertTrue(app.descendants(matching: .any)["undoCapsule"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "iphone-night")
    }

    /// The capsule's shape: it hugs its content, 44 pt tall, never wider than 360.
    @MainActor func assertShape(_ app: XCUIApplication, _ capsule: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(capsule.frame.height, 43.5, "44 pt tall: \(capsule.frame)", file: file, line: line)
        XCTAssertLessThanOrEqual(capsule.frame.width, 360.5, "at most 360 wide: \(capsule.frame)", file: file, line: line)
        XCTAssertLessThan(capsule.frame.width, app.windows.firstMatch.frame.width - 40, "it hugs, not full width",
                          file: file, line: line)
    }

    @MainActor func testOnTheIPhoneTheSavedCapsuleSitsRightOfTheChipAndUndoWorks() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad centres it: below")
        let app = launch()
        logDiaper(app)
        let capsule = el(app, "undoCapsule"), chip = app.buttons["babyChip"].firstMatch
        XCTAssertTrue(capsule.exists)
        assertShape(app, capsule)
        XCTAssertEqual(capsule.frame.midY, chip.frame.midY, accuracy: 4, "in the chip's row")
        XCTAssertGreaterThanOrEqual(capsule.frame.minX, chip.frame.maxX + 7, "right of the chip, with a gap")
        XCTAssertEqual(capsule.frame.maxX, app.windows.firstMatch.frame.width - 20, accuracy: 2, "at the row's trailing edge")
        XCTAssertGreaterThan(el(app, "dayRing").frame.minY, capsule.frame.maxY - 1, "it covers nothing under the row")
        shot(app, "iphone-saved")
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Diaper saved", "the same VoiceOver text")
        tap(app, "undo")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForNonExistence(timeout: 2), "Undo removes it")
        XCTAssertFalse(app.staticTexts["savedLine"].waitForExistence(timeout: 1), "and it does not come back")
    }

    @MainActor func testTheBabyToastIsTheSameCapsuleInTheSamePlace() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad centres it: below")
        let app = launch()
        switchToMia(app)
        let capsule = el(app, "undoCapsule"), chip = app.buttons["babyChip"].firstMatch
        assertShape(app, capsule)
        // beside the chip where it fits (a 17 Pro), else just below the chip row, centred (an SE: "Mia" and the toast are too wide together)
        if capsule.frame.minY < chip.frame.maxY {
            XCTAssertEqual(capsule.frame.midY, chip.frame.midY, accuracy: 4, "in the chip's row, not rising from the bottom")
            XCTAssertGreaterThanOrEqual(capsule.frame.minX, chip.frame.maxX + 7)
            XCTAssertGreaterThan(el(app, "dayRing").frame.minY, capsule.frame.maxY - 1, "beside the chip it covers nothing under the row")
        } else {
            XCTAssertLessThan(capsule.frame.minY, chip.frame.maxY + 20, "just below the chip row, not rising from the bottom")
            XCTAssertTrue(app.buttons["babyToastUndo"].isHittable, "Undo takes taps where it floats")
            XCTAssertEqual(capsule.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 2, "centred")
        }
        // below the chip it floats over the top of the page for its few seconds; the page does not move for it
        XCTAssertEqual(app.staticTexts["babyToast"].label, "Now showing Mia")
        shot(app, "iphone-toast")
        app.buttons["babyToastUndo"].tap()
        XCTAssertTrue(app.buttons["babyChip"].firstMatch.label.hasPrefix("Theo"), "Undo switches back")
    }

    @MainActor func testAtALargeTextSizeItDropsBelowTheChipRowCentred() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "phone only")
        let app = launch(size: "UICTContentSizeCategoryAccessibilityL")
        let ring = el(app, "dayRing")
        XCTAssertTrue(ring.waitForExistence(timeout: 10))
        sleep(1)
        let before = ring.frame
        logDiaper(app)
        let capsule = el(app, "undoCapsule"), chip = app.buttons["babyChip"].firstMatch
        XCTAssertEqual(ring.frame.minY, before.minY, accuracy: 0.5, "the capsule floats below the chip: Home does not move for it")
        XCTAssertEqual(ring.frame.height, before.height, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(capsule.frame.minY, chip.frame.maxY, "below the chip row")
        XCTAssertEqual(capsule.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 2, "centred")
        XCTAssertLessThanOrEqual(capsule.frame.width, 360.5)
        XCTAssertTrue(app.buttons["undo"].isHittable, "Undo is reachable")
        shot(app, "iphone-ax")
    }

    override func tearDown() {
        MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait }
        super.tearDown()
    }

    @MainActor func testInIPadLandscapeItIsCentredOverTheRingColumn() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
        XCUIDevice.shared.orientation = .landscapeLeft
        try centredOverTheRing(tag: "ipad-landscape")
    }

    @MainActor func testOnTheIPadItIsCentredOverTheRingColumn() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
        XCUIDevice.shared.orientation = .portrait
        try centredOverTheRing(tag: "ipad-portrait")
    }

    @MainActor func centredOverTheRing(tag: String) throws {
        let app = launch()
        let ring = el(app, "dayRing")
        XCTAssertTrue(ring.waitForExistence(timeout: 10))
        logDiaper(app)
        let capsule = el(app, "undoCapsule"), chip = app.buttons["babyChip"].firstMatch
        assertShape(app, capsule)
        XCTAssertEqual(capsule.frame.midY, chip.frame.midY, accuracy: 4, "in the chip's row")
        // the ring's frame carries its anchor labels, a few points off its circle's centre
        XCTAssertEqual(capsule.frame.midX, ring.frame.midX, accuracy: 6, "centred over the ring column")
        XCTAssertGreaterThanOrEqual(capsule.frame.minX, chip.frame.maxX + 7, "clear of the chip")
        shot(app, "\(tag)-saved")
        tap(app, "undo")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForNonExistence(timeout: 2))
        switchToMia(app)
        XCTAssertEqual(el(app, "undoCapsule").frame.midX, ring.frame.midX, accuracy: 6, "the toast too")
        shot(app, "\(tag)-toast")
    }
}
