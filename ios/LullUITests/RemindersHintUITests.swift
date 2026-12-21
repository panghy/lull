import XCTest

/// LUL-108: the "Turn on reminders" hint on Home. LULL_NOTIF_AUTH=off is a phone that has not been asked; "denied" one that said no.
/// The hint is the full card where it fits under the ring (the 17 Pro) and one line where it does not (the SE, the accessibility sizes);
/// the full card is one VoiceOver element with two actions, so its buttons are tapped by position, and the one line opens a sheet.
final class RemindersHintUITests: LullUITestCase {
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// The hint, full or compact.
    @MainActor private func hint(_ app: XCUIApplication) -> XCUIElement {
        let h = el(app, "remindersHint")
        XCTAssertTrue(h.waitForExistence(timeout: 10), "the hint shows")
        return h
    }
    @MainActor private func isCompact(_ h: XCUIElement) -> Bool { h.label == "Reminders are off" }

    /// Taps Turn on (`turnOn`) or Not now: in the sheet when the hint is one line, else on the full card's button.
    @MainActor private func press(_ app: XCUIApplication, turnOn: Bool) {
        let h = hint(app)
        if isCompact(h) {
            h.tap()
            let id = turnOn ? "remindersHint.sheet.turnOn" : "remindersHint.sheet.notNow"
            XCTAssertTrue(el(app, id).waitForExistence(timeout: 5), "the sheet's buttons")
            el(app, id).tap()
        } else {
            let f = h.frame
            // the buttons sit at the card's foot: Turn on first, Not now after it
            h.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: turnOn ? 60 : 170, dy: f.height - 34)).tap()
        }
    }

    @MainActor func testHintShowsWithNotificationsOffAndNotNowHidesIt() {
        let app = launch(extra: ["LULL_NOTIF_AUTH": "off"])
        let h = hint(app)
        if isCompact(h) {
            XCTAssertEqual(h.label, "Reminders are off")
            h.tap()
            XCTAssertTrue(el(app, "remindersHint.sheet.text").waitForExistence(timeout: 5))
            XCTAssertTrue(el(app, "remindersHint.sheet.text").label.hasPrefix("Get a nudge before"), el(app, "remindersHint.sheet.text").label)
        } else {
            XCTAssertTrue(h.label.hasPrefix("Turn on reminders. Get a nudge before"), h.label)
            XCTAssertFalse(app.buttons["remindersHint.turnOn"].exists, "one VoiceOver element: the buttons are its actions")
        }
        press(app, turnOn: false)
        XCTAssertTrue(el(app, "remindersHint").waitForNonExistence(timeout: 5), "Not now hides it")
    }

    @MainActor func testTurnOnAsksOnceAndTheHintIsGone() {
        let app = launch(extra: ["LULL_NOTIF_AUTH": "off"])
        _ = hint(app)
        press(app, turnOn: true)
        XCTAssertTrue(el(app, "remindersHint").waitForNonExistence(timeout: 5), "granted: gone")
    }

    @MainActor func testNoHintWhenNotificationsAreOn() {
        let app = launch()
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10))
        XCTAssertFalse(el(app, "remindersHint").waitForExistence(timeout: 2))
    }

    /// One notice card at a time: the pronoun question shows, the hint does not.
    @MainActor func testTheHintYieldsToTheQuestionCard() {
        let app = launch(extra: ["LULL_NOTIF_AUTH": "off", "LULL_BABY": "1"])
        XCTAssertTrue(el(app, "pronounCard").waitForExistence(timeout: 10), "the question shows")
        XCTAssertFalse(el(app, "remindersHint").waitForExistence(timeout: 2), "so the hint does not")
    }

    /// The missed-limit wording is in the full card's label, or in the compact line's sheet.
    @MainActor func testMissedVariantNamesTheLimitAndNotNowEndsItForGood() {
        let app = launch(now: "2026-12-08T18:10", extra: ["LULL_NOTIF_AUTH": "denied", "LULL_REMINDERS_HINT": "missed"])
        let h = hint(app)
        var text = h.label
        if isCompact(h) { h.tap(); XCTAssertTrue(el(app, "remindersHint.sheet.text").waitForExistence(timeout: 5)); text = el(app, "remindersHint.sheet.text").label }
        XCTAssertTrue(text.contains("You missed a reminder for") && text.contains("Turn on reminders?"), text)
        press(app, turnOn: false)
        XCTAssertTrue(el(app, "remindersHint").waitForNonExistence(timeout: 5))
    }
}
