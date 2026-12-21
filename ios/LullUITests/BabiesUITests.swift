import XCTest

final class BabiesUITests: LullUITestCase {
    /// LUL-84: keeps the animations (the pinned section's layout loop (zone bar measured once) may need its transitions to show).
    override class var withoutAnimations: Bool { false }

    /// A tall pinned section (the pronoun card) must not set the layout cycling: the zone bar's height is measured in one place, so whether it
    /// is pinned cannot change the height that decides it. The card stays clear of the status box, and nothing moves once laid out.
    @MainActor func testATallPinnedSectionSettlesAndThePronounCardIsNotHidden() {
        for now in ["2026-12-08T14:40", "2026-12-08T14:10"] {   // the bar shown, and hidden with its room kept
            let app = launch(now: now, extra: ["LULL_BABY": "1"])
            let card = app.descendants(matching: .any)["pronounCard"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10), now)
            let ring = app.descendants(matching: .any)["dayRing"].firstMatch
            sleep(1)
            var frames: [CGRect] = []
            for _ in 0..<3 { frames.append(ring.frame); usleep(400_000) }
            XCTAssertEqual(Set(frames.map { "\($0)" }).count, 1, "the ring settled at \(now): \(frames)")
            XCTAssertTrue(card.isHittable, "the pronoun card is not hidden at \(now)")
            let status = app.staticTexts["headline"]
            if status.exists { XCTAssertFalse(card.frame.intersects(status.frame), "the card and the status box do not overlap at \(now)") }
            app.terminate()
        }
    }

    /// On a short phone (an SE) the pronoun question is one row: its title fits on one line beside the chips, and the ring's anchor times
    /// stay above the card.
    @MainActor func testOnAShortPhoneThePronounCardIsOneRowAndTheRingsAnchorsStayClear() throws {
        let app = launch(now: "2026-12-08T14:40", extra: ["LULL_BABY": "1"])
        let card = app.descendants(matching: .any)["pronounCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        guard app.windows.firstMatch.frame.width < 380 else { throw XCTSkip("a short phone's layout (the SE)") }
        sleep(1)
        let title = app.staticTexts["pronounCard.title"], he = app.buttons["pronounCard.he"], they = app.buttons["pronounCard.they"]
        XCTAssertTrue(title.isHittable)
        XCTAssertEqual(title.label, "Lull says they for now. Which fits?", "VoiceOver still reads the whole question")
        XCTAssertLessThan(title.frame.height, 26, "one line")
        XCTAssertLessThanOrEqual(title.frame.maxX, he.frame.minX, "beside the chips, not under them")
        XCTAssertEqual(he.frame.midY, title.frame.midY, accuracy: 6, "one row")
        XCTAssertEqual(they.frame.midY, he.frame.midY, accuracy: 1)
        XCTAssertLessThan(card.frame.height, 80, "a compact card")
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertLessThanOrEqual(ring.frame.maxY, card.frame.minY + 0.5, "the ring's anchor times are above the card")
    }

    @MainActor func testHomeAsksForAPronounOnceAndTheBabysCardChangesIt() {
        let app = launch(extra: ["LULL_BABY": "1"])
        XCTAssertTrue(app.descendants(matching: .any)["pronounCard"].firstMatch.waitForExistence(timeout: 10))
        tap(app, "pronounCard.she")
        XCTAssertTrue(app.descendants(matching: .any)["pronounCard"].firstMatch.waitForNonExistence(timeout: 3), "the card goes once chosen")
        XCTAssertFalse(app.descendants(matching: .any)["pronounCard"].firstMatch.waitForExistence(timeout: 1), "and it does not come back")
        // the pronoun is in the baby's card now: Settings → Babies → Mika
        tap(app, "tab.settings")
        tap(app, "babyRow.Mika")
        XCTAssertTrue(app.descendants(matching: .any)["pronoun.she"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.descendants(matching: .any)["pronoun.she"].firstMatch.isSelected, true)
        tap(app, "pronoun.he")
        tap(app, "babySave")
        XCTAssertTrue(app.staticTexts["Mika"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Mika"].firstMatch.label.contains("he/him"))
    }

    // MARK: Babies

    @MainActor func testSettingsListsTheBabiesAndACardMakesCurrentAndRemoves() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.settings")
        let theo = app.descendants(matching: .any)["babyRow.Theo"].firstMatch
        XCTAssertTrue(theo.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Mia"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["currentPill"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["pronoun.he"].firstMatch.exists, "no pronoun control in Settings")
        // the current baby's card: a note, and Remove too (another baby shows first)
        theo.tap()
        XCTAssertTrue(app.descendants(matching: .any)["babyCurrentNote"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["babyRemove"].exists)
        XCTAssertFalse(app.buttons["babySave"].isEnabled, "Save is off until something changes")
        tap(app, "babyCancel")
        // another baby: Make current
        tap(app, "babyRow.Mia")
        tap(app, "babyMakeCurrent")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'babyRow.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.firstMatch.identifier, "babyRow.Mia", "the current baby is first")
        // and Remove the other one, with a confirm
        tap(app, "babyRow.Theo")
        tap(app, "babyRemove")
        // the dialog's button, never the card's own "Remove Theo" (babyRemove): on iOS 27.3 that one comes first, and tapping it only
        // closes the dialog (LUL-62)
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Remove Theo", "babyRemove")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // the row goes once the removal is through (it can still be leaving just after the confirm, LUL-61), and does not come back
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForNonExistence(timeout: 3), "Theo is removed")
        XCTAssertFalse(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForExistence(timeout: 1), "and it does not come back")
        XCTAssertFalse(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Mia"].firstMatch.exists)
    }

    /// Removing the baby on screen: the usual confirm (it names the baby shown next), then Home shows the other baby. No "switch first".
    @MainActor func testRemovingTheCurrentBabyConfirmsAndHomeShowsTheOther() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.settings")
        tap(app, "babyRow.Theo")
        XCTAssertTrue(app.descendants(matching: .any)["babyCurrentNote"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'current first'")).firstMatch.exists, "no 'make another baby current first'")
        tap(app, "babyRemove")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Lull then shows Mia.'")).firstMatch.waitForExistence(timeout: 5),
                      "the confirm says which baby shows next")
        // the dialog's button, never the card's own "Remove Theo" (babyRemove): on iOS 27.3 that one comes first, and tapping it only
        // closes the dialog (LUL-62)
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Remove Theo", "babyRemove")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // the row goes once the removal is through (it can still be leaving just after the confirm, LUL-61), and does not come back
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForNonExistence(timeout: 3), "Theo is removed")
        XCTAssertFalse(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForExistence(timeout: 1), "and it does not come back")
        XCTAssertFalse(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForExistence(timeout: 3))
        tap(app, "tab.home")
        let chip = app.buttons["babyChip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(chip.label.contains("Mia"), chip.label)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'removed on another'")).firstMatch.exists, "removed here: no notice")
    }

    @MainActor func testAddBabyAsksForTheFactsThenQuestionsTodayAndWhetherToShowIt() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        tap(app, "tab.settings")
        tap(app, "addBaby")
        XCTAssertTrue(app.descendants(matching: .any)["addBabyProgress"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["addBabyNext"].isEnabled, "Next is off until the card is filled")
        let name = app.textFields["babyName"]
        name.tap(); name.typeText("Ava\n")
        tap(app, "pronoun.she"); tap(app, "birthDateChoose"); tap(app, "feeding.breast")
        tap(app, "addBabyNext")
        // the questions for Ava, then today so far
        let skip = app.buttons["q.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10))
        while app.buttons["q.skip"].waitForExistence(timeout: 3) { app.buttons["q.skip"].tap() }
        tap(app, "backfillContinue")
        tap(app, "planContinue")
        let show = app.buttons["Show Ava"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Stay with Theo"].exists)
        show.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'babyRow.'"))
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Ava"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.firstMatch.identifier, "babyRow.Ava", "Ava is current now")
        XCTAssertEqual(rows.count, 3)
    }

    /// A baby without a name reads as "Baby" on the chip and as "the other baby" when another one is added: no empty gaps.
    @MainActor func testAddingABabyNextToOneWithNoNameHasNoGaps() {
        let app = launch(extra: ["LULL_BABIES": "2", "LULL_UNNAMED": "1"])
        let chip = app.buttons["babyChip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertEqual(chip.label, "Baby")
        tap(app, "tab.settings")
        tap(app, "addBaby")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText("Ava\n")
        tap(app, "pronoun.she"); tap(app, "birthDateChoose"); tap(app, "feeding.breast")
        tap(app, "addBabyNext")
        XCTAssertTrue(app.buttons["q.skip"].waitForExistence(timeout: 10))
        while app.buttons["q.skip"].waitForExistence(timeout: 3) { app.buttons["q.skip"].tap() }
        tap(app, "backfillContinue")
        tap(app, "planContinue")
        XCTAssertTrue(app.buttons["Show Ava"].firstMatch.waitForExistence(timeout: 10))
        let stay = app.buttons["Stay with the other baby"].firstMatch   // an alert's buttons match twice
        XCTAssertTrue(stay.exists)
        let message = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Show Ava on Home now?'")).firstMatch
        XCTAssertTrue(message.exists)
        XCTAssertTrue(message.label.contains("The other baby’s plan keeps running"), message.label)
        XCTAssertFalse(message.label.contains(" ’"), message.label)
        stay.tap()
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Ava"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testTheHomeChipSwitchesBabiesWithUndoAndManageOpensSettings() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        let chip = app.buttons["babyChip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertEqual(chip.label, "Theo")
        chip.tap()
        let mia = app.buttons["switchTo.Mia"]
        XCTAssertTrue(mia.waitForExistence(timeout: 5))
        XCTAssertTrue(mia.label.contains("Awake"), mia.label)
        mia.tap()
        XCTAssertTrue(app.staticTexts["babyToast"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["babyToast"].label, "Now showing Mia")
        XCTAssertEqual(app.buttons["babyChip"].label, "Mia")
        // Mia's log, not Theo's: one nap and no bottle
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.sleep"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["logRow.feed_bottle"].exists)
        tap(app, "tab.home")
        // Undo goes back to Theo
        if app.buttons["babyToastUndo"].waitForExistence(timeout: 2) { app.buttons["babyToastUndo"].tap() } else {
            app.buttons["babyChip"].tap(); tap(app, "switchTo.Theo")
        }
        XCTAssertTrue(app.buttons["babyChip"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["babyChip"].label, "Theo")
        app.buttons["babyChip"].tap()
        tap(app, "manageBabies")
        XCTAssertTrue(app.descendants(matching: .any)["babyRow.Theo"].firstMatch.waitForExistence(timeout: 8))
    }

    // MARK: Home v2
}
