import UIKit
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
    /// Where the page has no room under the ring (the SE, the accessibility sizes), the one line is at or below the fold, under the soft
    /// edge: scroll the page to its end, as a person does, and tap the line near its top left.
    @MainActor private func openOptions(_ app: XCUIApplication, _ h: XCUIElement) {
        let page = app.scrollViews["homeScroll"]
        for _ in 0..<2 where page.exists { page.swipeUp() }
        // the line may sit partly under the soft edge or the "more below" chevron: its top left, then its middle, then its tap
        let sheet = el(app, "remindersHint.sheet.text")
        for dy in [0.25, 0.5, 0.1] {
            h.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: dy)).tap()
            if sheet.waitForExistence(timeout: 2) { return }
        }
        if h.isHittable { h.tap() }
    }
    @MainActor private func isCompact(_ h: XCUIElement) -> Bool { h.label == "Reminders are off" }

    /// Taps Turn on (`turnOn`) or Not now: in the sheet when the hint is one line, else on the full card's button.
    @MainActor private func press(_ app: XCUIApplication, turnOn: Bool) {
        let h = hint(app)
        if isCompact(h) {
            openOptions(app, h)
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
            openOptions(app, h)
            XCTAssertTrue(el(app, "remindersHint.sheet.text").waitForExistence(timeout: 5))
            XCTAssertTrue(el(app, "remindersHint.sheet.text").label.hasPrefix("Get a nudge before"), el(app, "remindersHint.sheet.text").label)
        } else {
            XCTAssertTrue(h.label.hasPrefix("Turn on reminders. Get a nudge before"), h.label)
            // (the iPad's accessibility tree also lists the card's children; the element shape is unit-tested)
            if UIDevice.current.userInterfaceIdiom != .pad { XCTAssertFalse(app.buttons["remindersHint.turnOn"].exists, "one VoiceOver element: the buttons are its actions") }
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
        let compact = isCompact(h)
        if compact { openOptions(app, h); XCTAssertTrue(el(app, "remindersHint.sheet.text").waitForExistence(timeout: 5)); text = el(app, "remindersHint.sheet.text").label }
        XCTAssertTrue(text.contains("You missed a reminder for") && text.contains("Turn on reminders?"), text)
        if compact { el(app, "remindersHint.sheet.notNow").tap() } else { press(app, turnOn: false) }
        XCTAssertTrue(el(app, "remindersHint").waitForNonExistence(timeout: 5))
    }

    // MARK: the one line, its sheet, and the pictures (kept with the result: lifetime .keepAlways)

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    @MainActor private func launchAt(_ size: String?, extra: [String: String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launch()
        return app
    }

    /// Where the hint is one line, it is one VoiceOver button, and its tap opens the sheet with the full text and both buttons.
    @MainActor func testTheOneLineOpensTheSheetWithTheFullText() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad shows the full card")
        let app = launchAt("UICTContentSizeCategoryAccessibilityXXXL", extra: ["LULL_NOTIF_AUTH": "off"])
        let h = hint(app)
        XCTAssertEqual(h.label, "Reminders are off", "the one line at the accessibility sizes")
        keep(app, "ax5-compact-line-before-scroll")
        let page = app.scrollViews["homeScroll"]
        for _ in 0..<2 where page.exists { page.swipeUp() }
        keep(app, "ax5-compact-line")
        h.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.25)).tap()
        let text = el(app, "remindersHint.sheet.text")
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertTrue(text.label.hasPrefix("Get a nudge before"), text.label)
        XCTAssertTrue(el(app, "remindersHint.sheet.turnOn").exists && el(app, "remindersHint.sheet.notNow").exists)
        keep(app, "compact-sheet-open")
        el(app, "remindersHint.sheet.notNow").tap()
        XCTAssertTrue(el(app, "remindersHint").waitForNonExistence(timeout: 5), "the sheet's Not now is the card's: gone")
    }

    @MainActor func testPicturesWithTheQuestionCardAndAlone() {
        let withQuestion = launchAt(nil, extra: ["LULL_NOTIF_AUTH": "off", "LULL_BABY": "1"])
        XCTAssertTrue(el(withQuestion, "pronounCard").waitForExistence(timeout: 10))
        XCTAssertFalse(el(withQuestion, "remindersHint").exists)
        keep(withQuestion, "question-card-hint-hidden")
        withQuestion.terminate()
        let alone = launchAt(nil, extra: ["LULL_NOTIF_AUTH": "off"])
        _ = hint(alone)
        keep(alone, "hint-alone-default")
    }

    // MARK: r3: the sheet (default and AX5) and the iPad

    /// The one line's sheet at the default text size: sized to its content, with the two buttons the full width.
    @MainActor func testTheSheetAtTheDefaultSizeIsFittedWithFullWidthButtons() {
        let app = launchAt(nil, extra: ["LULL_NOTIF_AUTH": "off"])
        let h = hint(app)
        if !isCompact(h) { return }   // the iPad shows the full card (below)
        openOptions(app, h)
        let turnOn = el(app, "remindersHint.sheet.turnOn"), notNow = el(app, "remindersHint.sheet.notNow")
        XCTAssertTrue(turnOn.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(turnOn.frame.width, app.frame.width - 80, "full width")
        XCTAssertGreaterThan(notNow.frame.minY, turnOn.frame.maxY, "stacked")
        XCTAssertGreaterThan(turnOn.frame.height, 40)
        keep(app, "sheet-default-size")
    }
    /// The iPad has room in its scrolling column: the full card, at the default size and at AX5.
    @MainActor func testTheIPadShowsTheFullCard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        for (size, name) in [(nil, "ipad-default"), ("UICTContentSizeCategoryAccessibilityXXXL", "ipad-ax5")] as [(String?, String)] {
            let app = launchAt(size, extra: ["LULL_NOTIF_AUTH": "off"])
            let h = hint(app)
            XCTAssertNotEqual(h.label, "Reminders are off", "\(name): the full card")
            print("LUL-108 ipad: \(name) hint frame \(h.frame) in \(app.frame)")
            keep(app, name)
            app.terminate()
        }
    }
}
