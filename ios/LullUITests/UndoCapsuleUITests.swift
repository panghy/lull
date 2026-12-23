import XCTest

/// The narrow undo capsule: "Diaper saved · Undo" and "Now showing Mia · Undo" are one hugging glass capsule (44 pt, at most 360 pt) in the
/// chip's row: to the right of the chip on the iPhone, centred over the ring column on the iPad and the unfolded Duo, and just below the chip
/// row, centred, when it does not fit beside it (a large text size).
final class UndoCapsuleUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:], size: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_BABIES": "2", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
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

    /// The capsule's place on the iPhone (right of the chip, 44 pt, at most 360) is HomeLayoutTests.
    /// testOnTheIPhoneTheSavedCapsuleSitsRightOfTheChip (LUL-84 step 6a): rendered, no launch. Here: its Undo.
    @MainActor func testOnTheIPhoneTheSavedCapsulesUndoWorks() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad centres it: below")
        let app = launch()
        logDiaper(app)
        XCTAssertTrue(el(app, "undoCapsule").exists)
        shot(app, "iphone-saved")
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Diaper saved", "the same VoiceOver text")
        tap(app, "undo")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForNonExistence(timeout: 2), "Undo removes it")
        XCTAssertFalse(app.staticTexts["savedLine"].waitForExistence(timeout: 1), "and it does not come back")
    }

    /// The toast's place (beside the chip on the 17 Pro, below the chip row on the SE) is HomeLayoutTests.
    /// testTheBabyToastIsTheSameCapsuleInTheSamePlace (LUL-84 step 6b): rendered, no launch. Here, at a large text size (AX-L), where
    /// the capsule floats below the chip row over the pages: its words, its Undo hittable (nothing drawn over it: the header's zIndex,
    /// which the harness's frames cannot see; this was the deleted AX-L capsule test's isHittable), and Undo tapped switches back.
    @MainActor func testTheBabyToastsUndoSwitchesBack() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad: centredOverTheRing")
        let app = launch(size: "UICTContentSizeCategoryAccessibilityL")
        switchToMia(app)
        XCTAssertEqual(app.staticTexts["babyToast"].label, "Now showing Mia")
        let capsule = el(app, "undoCapsule"), chip = app.buttons["babyChip"].firstMatch, undo = app.buttons["babyToastUndo"]
        XCTAssertGreaterThanOrEqual(capsule.frame.minY, chip.frame.maxY, "at AX-L it floats below the chip row: \(capsule.frame) \(chip.frame)")
        XCTAssertTrue(undo.isHittable, "Undo takes taps where it floats: nothing is drawn over it")
        shot(app, "iphone-toast-ax")
        undo.tap()
        XCTAssertTrue(app.buttons["babyChip"].firstMatch.label.hasPrefix("Theo"), "Undo switches back")
    }

    // At a large text size the capsule drops below the chip row, centred: HomeLayoutTests.
    // testAtALargeTextSizeTheCapsuleDropsBelowTheChipRowCentred (LUL-84 step 6b): rendered, no launch.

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
