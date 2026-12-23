import XCTest

/// Home's status card: a long planner line is cut at two lines and opens in full in the card ("Got it" closes it); a short one is not
/// tappable.
final class StatusFullTextUITests: XCTestCase {
    static let long = "Mostly on track, though the morning nap ran 20 minutes short, so the next nap may come a little early; watch for sleepy cues from about 3:15 and aim to have him down by 3:45 so bedtime can stay at 7:00."
    @MainActor func launch(_ line: String?) -> XCUIApplication {
        let app = XCUIApplication()
        var env = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"]
        if let line { env["LULL_STATUS_LINE"] = line }
        app.launchEnvironment = env
        app.launch()
        return app
    }

    @MainActor func testALongStatusOpensInFullAndGotItCloses() {
        let app = launch(Self.long)
        let status = app.buttons["statusText"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), "a cut status is a button")
        XCTAssertTrue(status.label.contains("bedtime can stay at 7:00"), "VoiceOver reads all of it: \(status.label)")
        status.tap()
        let card = app.otherElements["card.status"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'bedtime can stay at 7:00'")).firstMatch.exists, "the full text")
        app.buttons["status.gotIt"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
    }

    @MainActor func testAShortStatusIsNotTappable() {
        let app = launch(nil)
        let line = app.staticTexts["statusCard"]
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["statusText"].exists, "nothing is cut: no button")
        // the status keeps its identifier either way (tests and automation always find it), as a plain group of its two texts
        let group = app.descendants(matching: .any)["statusText"].firstMatch
        XCTAssertTrue(group.exists, "the status is found when nothing is cut too")
        XCTAssertTrue(group.frame.contains(CGPoint(x: line.frame.midX, y: line.frame.midY)), "and holds the planner's line")
        line.tap()
        XCTAssertFalse(app.otherElements["card.status"].waitForExistence(timeout: 2), "no card")
    }
}
