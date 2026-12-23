import XCTest

/// LUL-81: the bottle follow-up card on Home, on the mock (LULL_BOTTLE_FOLLOWUP=1: a 120 ml formula bottle logged 4 minutes before
/// LULL_NOW). The three answers, each with its Undo. The P&D screenshots (LULL_SHOT_DIR=/path; skipped otherwise) are in testPhoneShots.
final class Lul81BottleFollowUpUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }
    private var dir: String? { ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 } }

    @MainActor private func shot(_ name: String) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/lul81-\(name).png"))
    }
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor private func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 10), id)
        let deadline = Date().addingTimeInterval(10)
        while !e.isEnabled && Date() < deadline { usleep(200_000) }
        e.tap()
    }
    @MainActor private func launch(_ now: String = "2026-12-08T16:14", textSize: String? = nil, evening: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_BOTTLE_FOLLOWUP": "1", "LULL_UITEST_NO_ANIM": "1"]
        if evening { app.launchEnvironment["LULL_EVENING"] = "1" }
        if let textSize { app.launchArguments = ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launch()
        return app
    }
    @MainActor private func card(_ app: XCUIApplication) -> XCUIElement { el(app, "bottleFollowUp") }
    @MainActor private func lineText(_ app: XCUIApplication) -> String {
        let l = el(app, "bottleFollowUp.line")
        return l.waitForExistence(timeout: 5) ? l.label : "(no line)"
    }

    @MainActor func testTheThreeAnswersEachWithUndo() {
        let app = launch()
        XCTAssertTrue(card(app).waitForExistence(timeout: 10), "the card asks about the fresh bottle")
        XCTAssertEqual(el(app, "bottleFollowUp.title").label, "How did the 4:10 bottle go?")
        XCTAssertEqual(el(app, "bottleFollowUp.detail").label, "120 ml formula")

        // Took it all: Noted while its Undo lasts; Undo: asked again
        tap(app, "bottleFollowUp.all")
        XCTAssertTrue(lineText(app).contains("Noted"), lineText(app))
        tap(app, "undo")
        XCTAssertTrue(el(app, "bottleFollowUp.all").waitForExistence(timeout: 5), "Undo brings the question back")

        // Took less: the editor; Took equal to Offered saves as Took it all
        tap(app, "bottleFollowUp.less")
        let save = app.buttons["tookLess.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertEqual(el(app, "tookLess.offered.value").label, "120 ml")
        XCTAssertEqual(el(app, "tookLess.took.value").label, "120 ml")
        XCTAssertEqual(save.label, "Took it all", "Took equals Offered: Save is Took it all")
        tap(app, "tookLess.took.plus")
        XCTAssertEqual(el(app, "tookLess.took.value").label, "120 ml", "Took cannot pass Offered")
        for _ in 0..<5 { tap(app, "tookLess.took.minus") }
        XCTAssertEqual(el(app, "tookLess.took.value").label, "95 ml")
        XCTAssertEqual(save.label, "Save")
        save.tap()
        XCTAssertTrue(lineText(app).contains("Noted"), "95 of 120 is over half: a quiet fact")
        tap(app, "undo")
        XCTAssertTrue(el(app, "bottleFollowUp.none").waitForExistence(timeout: 5))

        // Didn't take it: the plan moves the next feed
        tap(app, "bottleFollowUp.none")
        let moved = NSPredicate(format: "label BEGINSWITH 'Got it. Next feed moved to ~'")
        XCTAssertTrue(app.descendants(matching: .any).matching(moved).firstMatch.waitForExistence(timeout: 10), lineText(app))
        tap(app, "undo")
        XCTAssertTrue(el(app, "bottleFollowUp.all").waitForExistence(timeout: 5), "Undo of Didn't take it asks again")

        // P&D (d): without Undo, the line stays as long as the Undo, then the card goes
        tap(app, "bottleFollowUp.all")
        XCTAssertTrue(lineText(app).contains("Noted"), lineText(app))
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 12), "gone once the Undo has run out (8 s)")
    }

    /// P&D: the card at the default and XXXL sizes, the Took less editor, Didn't take it with the new time, and the dark Home at night.
    @MainActor func testPhoneShots() throws {
        try XCTSkipIf(dir == nil, "LULL_SHOT_DIR not set")
        var app = launch()
        XCTAssertTrue(card(app).waitForExistence(timeout: 10))
        sleep(1); shot("1-card")
        tap(app, "bottleFollowUp.less")
        XCTAssertTrue(app.buttons["tookLess.save"].waitForExistence(timeout: 5))
        for _ in 0..<8 { tap(app, "tookLess.took.minus") }
        sleep(1); shot("2-took-less")
        tap(app, "tookLess.cancel")
        tap(app, "bottleFollowUp.none")
        let moved = NSPredicate(format: "label BEGINSWITH 'Got it. Next feed moved to ~'")
        XCTAssertTrue(app.descendants(matching: .any).matching(moved).firstMatch.waitForExistence(timeout: 10))
        shot("3-didnt-take-it")
        app.terminate()

        app = launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssertTrue(card(app).waitForExistence(timeout: 10))
        sleep(1); shot("4-card-xxxl")
        app.terminate()

        app = launch("2026-12-08T21:44", evening: true)
        XCTAssertTrue(card(app).waitForExistence(timeout: 10))
        sleep(1); shot("5-night")
    }
}
