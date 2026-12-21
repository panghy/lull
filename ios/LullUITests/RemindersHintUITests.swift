import XCTest

/// LUL-108: the "Turn on reminders" hint on Home. LULL_NOTIF_AUTH=off is a phone that has not been asked; "denied" one that said no.
final class RemindersHintUITests: LullUITestCase {
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor func testHintShowsWithNotificationsOffAndNotNowHidesIt() {
        let app = launch(extra: ["LULL_NOTIF_AUTH": "off"])
        XCTAssertTrue(el(app, "remindersHint").waitForExistence(timeout: 10), "the hint shows")
        XCTAssertTrue(el(app, "remindersHint.turnOn").exists)
        XCTAssertTrue(el(app, "remindersHint.text").label.hasPrefix("Turn on reminders. Get a nudge before"), el(app, "remindersHint.text").label)
        tap(app, "remindersHint.notNow")
        XCTAssertTrue(el(app, "remindersHint").waitForNonExistence(timeout: 5), "Not now hides it")
    }

    @MainActor func testTurnOnAsksOnceAndTheHintIsGone() {
        let app = launch(extra: ["LULL_NOTIF_AUTH": "off"])
        XCTAssertTrue(el(app, "remindersHint").waitForExistence(timeout: 10))
        tap(app, "remindersHint.turnOn")
        XCTAssertTrue(el(app, "remindersHint").waitForNonExistence(timeout: 5), "granted: gone")
    }

    @MainActor func testNoHintWhenNotificationsAreOn() {
        let app = launch()
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10))
        XCTAssertFalse(el(app, "remindersHint").waitForExistence(timeout: 2))
    }

    @MainActor func testMissedVariantNamesTheLimitAndNotNowEndsItForGood() {
        let app = launch(now: "2026-12-08T18:10", extra: ["LULL_NOTIF_AUTH": "denied", "LULL_REMINDERS_HINT": "missed", "LULL_BABY": "1"])
        XCTAssertTrue(el(app, "remindersHint").waitForExistence(timeout: 10), "the missed-limit hint shows")
        let label = el(app, "remindersHint.text").label
        XCTAssertTrue(label.contains("You missed a reminder for Mika's") && label.contains("Turn on reminders?"), label)
        tap(app, "remindersHint.notNow")
        XCTAssertTrue(el(app, "remindersHint").waitForNonExistence(timeout: 5))
    }
}
