import XCTest

final class HistoryEditUITests: LullUITestCase {
    /// Every field of a feed can be edited from History: a bottle's amounts and milk, a breast feed's sides, the side it ended on,
    /// the minutes on each side and its times.
    @MainActor func testHistoryEditsEveryFieldOfAFeed() {
        let app = launch()
        // a bottle from the Log sheet: 90 ml of formula (the seeded events' ids are not UUIDs, so the mock server refuses edits to them)
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Bottle"].firstMatch.tap(); tap(app, "ml.90")
        app.buttons["milk.formula"].firstMatch.tap()
        tap(app, "bottle.save")
        tap(app, "tab.history")
        let bottle = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '90 ml'")).firstMatch
        XCTAssertTrue(bottle.waitForExistence(timeout: 8))
        bottle.tap()
        XCTAssertTrue(app.descendants(matching: .any)["feedType"].firstMatch.waitForExistence(timeout: 5), "breast or bottle can be changed")
        tap(app, "editTaken.plus"); tap(app, "editTaken.plus")
        XCTAssertEqual(app.staticTexts["editTaken.value"].label, "100 ml")
        let unfinished = app.switches["editUnfinished"]
        XCTAssertTrue(unfinished.waitForExistence(timeout: 5))
        unfinished.switches.firstMatch.exists ? unfinished.switches.firstMatch.tap() : unfinished.tap()
        XCTAssertEqual(unfinished.value as? String, "1")
        if !app.buttons["editOffered.plus"].isHittable { app.swipeDown() }
        tap(app, "editOffered.plus")
        XCTAssertEqual(app.staticTexts["editOffered.value"].label, "105 ml")
        let milk = app.segmentedControls["milk"]
        if !milk.isHittable { app.swipeDown() }
        milk.buttons["Breast milk"].tap()
        tap(app, "saveEvent")
        let saved = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '100 ml'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "the amount was saved")
        XCTAssertTrue(saved.label.contains("breast milk"), saved.label)
        // a past breast feed on the left, from the Log sheet
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Breast"].firstMatch.tap(); tap(app, "feed.past")
        let pastMinus = app.buttons["pastStart.minus5"].firstMatch
        XCTAssertTrue(pastMinus.waitForExistence(timeout: 8))
        for _ in 0..<4 { pastMinus.tap() }
        tap(app, "pastSave")
        let breast = app.buttons.matching(identifier: "logRow.feed_breast").firstMatch
        XCTAssertTrue(breast.waitForExistence(timeout: 5))
        XCTAssertTrue(breast.label.contains("Left"), breast.label)
        let before = breast.label
        breast.tap()
        app.segmentedControls["side"].buttons["Both"].tap()
        app.segmentedControls["endedOn"].buttons["Left"].tap()
        // a past feed has no minutes per side: each says so, and Add minutes starts from what the 20 minute feed leaves
        XCTAssertEqual(app.staticTexts["minutes.right.value"].label, "Not timed")
        XCTAssertFalse(app.buttons["minutes.right.minus"].exists, "no stepper on a side without minutes")
        tap(app, "minutes.right.add")
        XCTAssertEqual(app.staticTexts["minutes.right.value"].label, "20 min")
        let rightMinus = app.buttons["minutes.right.minus"].firstMatch
        XCTAssertTrue(rightMinus.waitForExistence(timeout: 8))
        for _ in 0..<14 { rightMinus.tap() }
        tap(app, "minutes.left.add")
        XCTAssertEqual(app.staticTexts["minutes.left.value"].label, "14 min", "the 14 minutes the right side leaves")
        XCTAssertTrue(app.staticTexts["feedSummary"].label.hasPrefix("Fed 20 min"), app.staticTexts["feedSummary"].label)
        // the time card is under the Delete bar now: the form shows through the bar's fade, so XCUITest would call it hittable and
        // tap Delete; scroll it up first, as a person would
        app.swipeUp()
        tap(app, "start.minus5")
        tap(app, "saveEvent")
        let edited = app.buttons.matching(identifier: "logRow.feed_breast").firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 5))
        XCTAssertTrue(edited.label.contains("Right + Left"), "it ended on the left: \(edited.label)")
        XCTAssertNotEqual(edited.label, before, "the start moved")
        // LUL-84 step 5 (from testARefusedEditSaysWhyOnHistory, deleted; FeedEditTests.testARefusedEditShowsTheServersWords has the
        // words): a refused edit says why on History, and a tap dismisses it. The mock refuses the seeded 120 ml bottle (its id is
        // not a UUID).
        let seeded = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '120 ml'")).firstMatch
        if !seeded.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(seeded.waitForExistence(timeout: 5))
        seeded.tap()
        tap(app, "editTaken.plus")
        tap(app, "saveEvent")
        let err = app.descendants(matching: .any)["logError"].firstMatch
        XCTAssertTrue(err.waitForExistence(timeout: 8))
        XCTAssertTrue(err.label.contains("Lull could not save that change: id: must be a UUID"), err.label)
        err.tap()
        XCTAssertTrue(app.descendants(matching: .any)["logError"].firstMatch.waitForNonExistence(timeout: 2), "a tap dismisses it")
    }

    /// A note typed in the bottle sheet: one line in History, and in the editor (your own entry carries no name).
    @MainActor func testANoteFromTheLogSheetShowsInHistoryAndTheEditor() {
        let app = launch()
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Bottle"].firstMatch.tap(); tap(app, "ml.90")
        let note = app.textFields["logNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap(); note.typeText("slow feeder today\n")
        tap(app, "bottle.save")
        tap(app, "tab.history")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '90 ml'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Note: slow feeder today"), row.label)
        XCTAssertFalse(row.label.contains("Logged by"), "your own entry carries no name: \(row.label)")
        row.tap()
        let edit = app.textFields["editNote"]
        if !edit.waitForExistence(timeout: 2) { app.swipeUp() }   // below the times on a small phone
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(edit.value as? String, "slow feeder today")
        XCTAssertFalse(app.staticTexts["loggedBy"].exists, "your own entry carries no name")
    }

    /// Another member's entry says who logged it, with its note, in History and in the ring's group popover.
    @MainActor func testAPartnersEntryShowsTheirNameAndNote() {
        let app = launch(extra: ["LULL_RING_FEEDS": "1", "LULL_PARTNER": "1"])
        let group = app.descendants(matching: .any)["ring.entries"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        group.tap()
        let rows = app.descendants(matching: .any).matching(identifier: "ringEntries.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.element(boundBy: 2).label.contains("Took it slowly, burped twice"), rows.element(boundBy: 2).label)
        XCTAssertTrue(rows.element(boundBy: 2).label.contains("Logged by Sam"), "VoiceOver reads the bare name with its prefix: \(rows.element(boundBy: 2).label)")
        XCTAssertFalse(rows.element(boundBy: 3).label.contains("Clement"), "your own entry: no name")
        // outside: closes the popover (the system's dismiss region; the pinned header takes a tap at the very top)
        let outside = app.otherElements["PopoverDismissRegion"]
        if outside.exists { outside.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap() }
        XCTAssertTrue(app.staticTexts["ringEntries.header"].waitForNonExistence(timeout: 2))
        tap(app, "tab.history")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '60 ml'")).firstMatch
        if !row.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(row.label.contains("Logged by Sam") && row.label.contains("Took it slowly"), row.label)
        row.tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "editor opens for partner's entry")
        let loggedBy = app.staticTexts["loggedBy"].firstMatch
        if !loggedBy.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(loggedBy.waitForExistence(timeout: 5), "partner's name shows in editor footer")
        XCTAssertEqual(loggedBy.label, "Logged by Sam")
    }

    /// LUL-55: the editor's bar reads [ × ] [ 🗑 ]  Edit  [ Save ]. The trash is in reach without scrolling, asks before it deletes, and
    /// the × (labelled Cancel) still closes the editor.
    @MainActor func testTheEditorsTrashSitsBesideTheCloseAndAsksBeforeDeleting() {
        let app = launch()
        tap(app, "logButton"); tap(app, "tile.diaper"); tap(app, "diaper.wet")
        tap(app, "tab.history")
        let rows = app.buttons.matching(identifier: "logRow.diaper")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        let before = rows.count
        rows.firstMatch.tap()
        let cancel = app.buttons["closeEvent"], trash = app.buttons["deleteEvent"], save = app.buttons["saveEvent"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(trash.exists); XCTAssertTrue(trash.isHittable, "in the bar: no scrolling to reach it")
        XCTAssertEqual(trash.label, "Delete")
        XCTAssertLessThan(cancel.frame.maxX, trash.frame.minX + 1, "× far left, the trash right beside it")
        XCTAssertLessThan(trash.frame.maxX, save.frame.minX, "on the left, opposite Save")
        XCTAssertEqual(trash.frame.midY, save.frame.midY, accuracy: 6, "in the same bar")
        XCTAssertEqual(cancel.label, "Cancel", "the × reads Cancel to VoiceOver")
        // the time sits in a glass card: "When" is inset well clear of the section's rounded clip (flush, it lost the left of its "W")
        let when = app.staticTexts["When"].firstMatch, form = app.descendants(matching: .any)["eventForm"].firstMatch
        XCTAssertTrue(when.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(when.frame.minX - form.frame.minX, 28, "When \(when.frame) in the form \(form.frame)")
        // the × closes without deleting
        cancel.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5), "closed")
        XCTAssertEqual(rows.count, before)
        // the trash asks first; Delete deletes and closes
        rows.firstMatch.tap()
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
        let confirm = app.buttons["confirmDelete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "never deletes silently")
        XCTAssertTrue(save.exists, "still open while it asks")
        confirm.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5), "the editor closed")
        XCTAssertEqual(rows.count, before - 1, "deleted")
    }

    @MainActor func testEditAcrossMidnight() {
        let app = launch(now: "2026-12-08T00:30")
        tap(app, "logButton")
        tap(app, "tile.diaper")
        tap(app, "diaper.wet")
        tap(app, "tab.history")
        // the new diaper is under Today
        let row = app.buttons["logRow.diaper"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["dayTitle"].label, "Tuesday 8 December")
        row.tap()
        let startMinus = app.buttons["start.minus5"].firstMatch
        XCTAssertTrue(startMinus.waitForExistence(timeout: 8))
        for _ in 0..<12 { startMinus.tap() } // an hour back
        tap(app, "saveEvent")
        // it is now on Monday, 11:30 PM, with the night sleep that began that evening
        XCTAssertTrue(app.buttons["logRow.diaper"].waitForNonExistence(timeout: 2), "no longer today")
        XCTAssertFalse(app.buttons["logRow.diaper"].waitForExistence(timeout: 1), "and it does not come back")
        tap(app, "dayChip.2026-12-07")
        let moved = app.buttons.matching(identifier: "logRow.diaper").firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 5))
        XCTAssertTrue(moved.label.contains("11:30 PM"), moved.label)
        XCTAssertTrue(app.buttons["logRow.sleep"].exists)
    }
}
