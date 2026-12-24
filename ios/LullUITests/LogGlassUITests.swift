import XCTest

/// The one time picker (option B) in every log form, and the Liquid Glass log sheets.
final class LogGlassUITests: LullUITestCase {
    /// LUL-84: keeps the animations (it measures the glass as drawn).
    override class var withoutAnimations: Bool { false }

    @MainActor func testTheTimeOpensTheWheelInAPopoverOverTheCard() {
        let app = launch()
        tap(app, "btn.asleep"); keepLayoutShot("log sheet default size"); tap(app, "start.minus5")
        tap(app, "start.open")
        XCTAssertTrue(app.datePickers["start.wheel"].waitForExistence(timeout: 5) || app.pickerWheels.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Only up to now (2:10 PM)"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["card.asleep"].exists, "the card stays under it")
        tap(app, "start.wheelDone")
        XCTAssertTrue(app.buttons["start.wheelDone"].waitForNonExistence(timeout: 2))
        XCTAssertEqual(app.staticTexts["start.hint"].label, "5 min ago", "Done keeps the time")
    }

    @MainActor func testTheSleepEntryIsACardThatLogsWithItsLength() {
        let app = launch()
        tap(app, "logButton"); tap(app, "tile.sleep")
        XCTAssertTrue(app.descendants(matching: .any)["card.sleep"].waitForExistence(timeout: 8), "the shared card")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.buttons["card.back"].exists, "a round Back to the menu")
        } else {
            XCTAssertFalse(app.buttons["card.back"].exists, "the iPad's menu was a popover: nothing to go back to")
        }
        XCTAssertEqual(app.buttons["sleep.save"].label, "Log sleep")
        for _ in 0..<4 { tap(app, "start.minus5") }   // asleep 20 min ago
        app.switches["stillAsleep"].switches.firstMatch.tap()   // it ended: now
        XCTAssertTrue(app.buttons["end.open"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["sleep.save"].label, "Log sleep · 20 min")
        tap(app, "sleep.save")
        XCTAssertTrue(app.descendants(matching: .any)["card.sleep"].waitForNonExistence(timeout: 3), "logged and closed")
    }

    @MainActor func testTheBottleSaysWhatItLogs() {
        let app = launch()
        tap(app, "btn.feeding"); app.segmentedControls["feedKind"].buttons["Bottle"].tap()
        tap(app, "ml.90")
        XCTAssertEqual(app.buttons["bottle.save"].label, "Log bottle · 90 ml")
    }

    @MainActor func testOnTheIPadTheFeedSheetIsA560By720FormSheet() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("the iPad's form sheet") }
        let app = launch()
        tap(app, "btn.feeding")
        let card = app.otherElements["card.feed"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        // the card's frame is its children's (its 24 pt side margins, ActionCardLayout.horizontalPadding since #241, are outside it); its
        // content reaches the 720 pt sheet's bottom. This test never ran on the iPad before LUL-62's class split, so it still said 20
        XCTAssertEqual(card.frame.width + 2 * 24, 560, accuracy: 4, "\(card.frame)")
        XCTAssertGreaterThan(card.frame.height, 660, "the full 720 pt, not fitted to the content: \(card.frame)")
        XCTAssertLessThanOrEqual(card.frame.height, 720, "\(card.frame)")
    }
}
