import XCTest

/// Run on an iPad simulator (skipped on iPhone): the layout follows the window.
final class IPadUITests: XCTestCase {
    /// These tests expect a large iPad's room for a full popover; an iPad mini opens the card where a popover does not fit
    /// (testOnAnIPadMiniALowBadgeOpensTheCardAndAWellPlacedOneAFullPopover).
    @MainActor func skipOnAnIPadMini(_ app: XCUIApplication) throws {
        let w = app.windows.firstMatch.frame
        if min(w.width, w.height) < 800 { app.terminate(); XUIDeviceReset(); throw XCTSkip("an iPad mini's room: the card where a popover does not fit") }
    }

    @MainActor func launch(_ extra: [String: String] = [:]) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }

    @MainActor func testLandscapeHasARailAndTheRingBesideTheStatusAndButtons() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        let home = app.buttons["tab.home"]
        XCTAssertTrue(home.waitForExistence(timeout: 8))
        for id in ["tab.home", "tab.chat", "tab.history", "tab.settings", "logButton"] { XCTAssertTrue(app.buttons[id].exists, id) }
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 5))
        let asleep = app.buttons["btn.asleep"]
        XCTAssertTrue(asleep.exists)
        XCTAssertGreaterThan(asleep.frame.minX, ring.frame.maxX - 40, "the buttons are in the column to the right of the ring")
        XCTAssertGreaterThan(ring.frame.minX, home.frame.maxX - 1, "the ring is beside the rail, not under it")
        // the rail works
        app.buttons["tab.chat"].tap()
        XCTAssertTrue(app.textFields["chatInput"].waitForExistence(timeout: 5) || app.textViews["chatInput"].waitForExistence(timeout: 2))
        app.buttons["tab.home"].tap()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
    }

    @MainActor func testPortraitUsesTheSideRailAndOneColumn() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch()
        XCTAssertTrue(app.buttons["logButton"].waitForExistence(timeout: 8))
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(ring.frame.width, 250)
        // RingMetrics.padMaxSide: #240 raised the iPad ring's cap from 620 to 760 for the 13 inch (LUL-59); the ring also stays within the
        // column beside the rail
        XCTAssertLessThanOrEqual(ring.frame.width, 760.5)
        XCTAssertLessThanOrEqual(ring.frame.maxX, app.frame.width + 0.5, "inside the window")
        let bar = app.buttons["tab.home"]
        XCTAssertLessThan(bar.frame.minX, app.frame.width * 0.2, "the rail is at the left edge, no floating bar")
        XCTAssertGreaterThanOrEqual(ring.frame.minX, bar.frame.maxX - 1, "the ring is beside the rail")
        XCTAssertFalse(app.descendants(matching: .any)["pageDots"].exists, "no Home paging")
        XCTAssertTrue(app.buttons["btn.asleep"].isHittable || app.buttons["btn.asleep"].exists)
    }

    /// The baby's name chip is at the top left of the Home column in both orientations, and switching shows the toast with Undo.
    @MainActor func testTheBabyChipSwitchesInLandscapeAndPortrait() throws {
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let app = try launch(["LULL_BABIES": "2"])
            let chip = app.buttons["babyChip"]
            XCTAssertTrue(chip.waitForExistence(timeout: 10), "\(orientation.rawValue)")
            XCTAssertEqual(chip.label, "Theo")
            let ring = app.descendants(matching: .any)["dayRing"].firstMatch
            XCTAssertTrue(ring.waitForExistence(timeout: 5))
            XCTAssertLessThan(chip.frame.maxY, ring.frame.minY + 40, "the chip is above the ring")
            XCTAssertLessThan(chip.frame.minX, ring.frame.midX, "on the left of the Home column")
            if orientation == .landscapeLeft {
                XCTAssertGreaterThan(chip.frame.minX, app.buttons["tab.home"].frame.maxX - 1, "beside the rail, not under it")
            }
            chip.tap()
            let mia = app.buttons["switchTo.Mia"]
            XCTAssertTrue(mia.waitForExistence(timeout: 5))
            mia.tap()
            XCTAssertTrue(app.staticTexts["babyToast"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["babyToastUndo"].isHittable)
            app.buttons["babyToastUndo"].tap()
            XCTAssertEqual(app.buttons["babyChip"].label, "Theo")
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor func testLandscapeShowsTheTodayTimelineInTheRightColumn() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        let tl = app.descendants(matching: .any)["todayTimeline"].firstMatch
        XCTAssertTrue(tl.waitForExistence(timeout: 8))
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertGreaterThan(tl.frame.minX, ring.frame.maxX - 40, "the timeline is in the column to the right of the ring")
        let earlier = app.descendants(matching: .any)["timeline.heading.earlier"].firstMatch
        XCTAssertTrue(earlier.exists, "Earlier today")
        // LUL-70, LUL-133, LUL-159: the Now row sits in its own Now section above Earlier today and omits the duplicate live duration on regular width
        let nowRow = app.descendants(matching: .any)["timeline.now"].firstMatch
        XCTAssertTrue(nowRow.exists, "the Now row")
        XCTAssertTrue(nowRow.label.hasPrefix("Awake now, since "), nowRow.label)
        XCTAssertEqual(nowRow.label.components(separatedBy: ", ").count, 2, "LUL-133: regular width omits live duration from the Now row: \(nowRow.label)")
        XCTAssertFalse(nowRow.label.contains("minute") || nowRow.label.contains("hour"), "LUL-133: regular width omits live duration: \(nowRow.label)")
        XCTAssertLessThan(nowRow.frame.minY, earlier.frame.minY, "above Earlier today")
    }

    @MainActor func testTappingANapOnTheRingOpensAPopoverNotASheet() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        let planned = app.descendants(matching: .any)["ring.planned"].firstMatch
        XCTAssertTrue(planned.waitForExistence(timeout: 8))
        try skipOnAnIPadMini(app)
        planned.tap()
        XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 5), "the plan card is a popover on the iPad")
        XCTAssertTrue(app.staticTexts["ringCard.why"].waitForExistence(timeout: 5))
    }

    @MainActor func testOnTheIPadAGroupShowsEachEntryInFullWithEdit() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["LULL_RING_FEEDS": "1"])
        let group = app.descendants(matching: .any)["ring.entries"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        group.tap()
        let pop = app.descendants(matching: .any)["padGroup"].firstMatch
        XCTAssertTrue(pop.waitForExistence(timeout: 5))
        XCTAssertTrue(app.popovers.firstMatch.exists, "a popover at the marker")
        XCTAssertEqual(pop.frame.width, 480, accuracy: 24, "480 wide")
        XCTAssertTrue(app.staticTexts["4 entries"].exists)
        let rows = app.descendants(matching: .any).matching(identifier: "padGroup.row")
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("Offered 90 ml") || rows.element(boundBy: 0).label.contains("90 ml formula"), rows.element(boundBy: 0).label)
        app.buttons.matching(identifier: "padGroup.edit").element(boundBy: 3).tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "Edit opens that entry's editor")
        XUIDeviceReset()
    }

    /// On an iPad mini a ring popup is a popover only where it fits from its target (LUL-73: under, over, beside, else the card): the 7:20
    /// bottle, low on the left, has no room under or over it for its editor: beside it where that fits (portrait), else the card (landscape);
    /// the predicted bottle near the top opens its full-size popover clear of its ghost; in portrait and in landscape.
    @MainActor func testOnAnIPadMiniALowBadgeOpensTheCardAndAWellPlacedOneAFullPopover() throws {
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let app = try launch(["LULL_EARLY_FEED": "1", "LULL_FEED_PREDICTIONS": "1"])
            XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 8))
            let win = app.windows.firstMatch.frame
            guard min(win.width, win.height) < 800 else { app.terminate(); XUIDeviceReset(); throw XCTSkip("an iPad mini's room") }
            // low on the left: no room under or over it for the editor, so beside it (portrait) or the card (landscape: 700 pt fit nowhere)
            let early = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'ring.entry' AND label CONTAINS '7:20'")).firstMatch
            XCTAssertTrue(early.waitForExistence(timeout: 5))
            XCTAssertGreaterThan(early.frame.midY, app.descendants(matching: .any)["dayRing"].firstMatch.frame.midY, "low on the ring")
            early.tap()
            XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "the editor")
            XCTAssertEqual(app.popovers.count, orientation == .portrait ? 1 : 0, "beside it in portrait, the card in landscape (\(orientation.rawValue))")
            if app.popovers.count > 0 {
                let p = app.popovers.firstMatch.frame
                XCTAssertGreaterThanOrEqual(p.minX, early.frame.maxX - 1, "beside the badge, not over it")
                XCTAssertGreaterThanOrEqual(p.height, 690, "the whole 700 points, never squashed")
                XCTAssertTrue(win.contains(p), "whole, inside the window")
            }
            XCTAssertTrue(app.buttons["saveEvent"].isHittable)
            app.terminate()
            // near the top: the predicted bottle's card fits under its ghost, full size
            let b = try launch(["LULL_EARLY_FEED": "1", "LULL_FEED_PREDICTIONS": "1"])
            let ghost = b.descendants(matching: .any)["ring.predicted"].firstMatch
            XCTAssertTrue(ghost.waitForExistence(timeout: 8))
            ghost.tap()
            let card = b.descendants(matching: .any)["card.predicted"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            XCTAssertEqual(b.popovers.count, 1, "a popover (\(orientation.rawValue))")
            // under the ghost, or beside it where under would cover the ring's countdown (LUL-2): never over the ghost
            XCTAssertFalse(card.frame.insetBy(dx: 1, dy: 1).intersects(ghost.frame), "clear of the ghost: \(card.frame) vs \(ghost.frame)")
            XCTAssertTrue(win.contains(card.frame), "whole, inside the window")
            for id in ["predictedFeed.title", "predictedFeed.summary", "predictedFeed.log"] {
                XCTAssertTrue(b.descendants(matching: .any)[id].firstMatch.isHittable, "\(id) shows (\(orientation.rawValue))")
            }
            b.terminate()
        }
        XUIDeviceReset()
    }

    @MainActor func testOnTheIPadAPastNapShowsItInFullAndEditNapOpensItsEditor() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        // the day's first nap, by its label: which nap the first match is depends on the ring's size
        let nap = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'ring.sleep' AND label CONTAINS '9:10'")).firstMatch
        XCTAssertTrue(nap.waitForExistence(timeout: 8))
        try skipOnAnIPadMini(app)
        nap.tap()
        let pop = app.descendants(matching: .any)["padNap"].firstMatch
        XCTAssertTrue(pop.waitForExistence(timeout: 5))
        XCTAssertEqual(pop.frame.width, 500, accuracy: 24, "500 wide")
        XCTAssertTrue(app.staticTexts["Nap 1"].exists, "the day's first nap")
        // today's plan has dropped this nap's row; the nap keeps the row it was planned with (plannedRow), so it is compared with it
        let planned = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Planned'")).firstMatch
        XCTAssertTrue(planned.waitForExistence(timeout: 3), "Planned, from the row it was planned with")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Actual'")).firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Fell asleep'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["padNap.ask"].waitForExistence(timeout: 3))
        tap(app, "padNap.edit")
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5))
        XUIDeviceReset()
    }

    /// One badge opens its editor: a 440 point popover where its 700 points fit under, over or beside the badge (portrait, a badge near the
    /// top; the 13 inch in landscape), else the card; never a squashed popover, never over the badge.
    @MainActor func testOnTheIPadOneBadgeOpensItsEditorInA440PointPopover() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["LULL_RING_FEEDS": "1"])
        let badge = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'ring.entry' AND label CONTAINS '1:40'")).firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 8))
        badge.tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "straight to the editor")
        app.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
        let land = try launch(["LULL_RING_FEEDS": "1"])
        let b = land.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'ring.entry' AND label CONTAINS '1:40'")).firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 8))
        b.tap()
        XCTAssertTrue(land.buttons["saveEvent"].waitForExistence(timeout: 5))
        // RingPopover.placement: a popover only where its 700 points (and the 13 pt arrow and 12 pt margin) fit under, over or beside the
        // badge (LUL-73), else the card. Which one depends on the iPad: the 11 inch has no such room in landscape (its page is under 700 pt
        // tall); the 13 inch has it (LUL-59: this test said "never in landscape", true only of the smaller iPads). Never a squashed
        // popover, never one over its badge, always whole on the screen.
        let window = land.windows.firstMatch.frame
        // the 13 inch in landscape (its page over 1000 pt both ways): the editor fits beside or under the badge, so always the popover
        if min(window.width, window.height) > 1000 {
            XCTAssertTrue(land.popovers.firstMatch.waitForExistence(timeout: 3))
            XCTAssertEqual(land.popovers.count, 1, "the 13 inch in landscape: a popover, not the card (\(window))")
        }
        if land.popovers.count > 0 {
            let p = land.popovers.firstMatch.frame
            XCTAssertGreaterThanOrEqual(p.height, 690, "the whole 700 points, never squashed")
            XCTAssertFalse(p.insetBy(dx: 1, dy: 1).intersects(b.frame), "never over the badge: \(p) vs \(b.frame)")
            XCTAssertTrue(window.contains(p), "whole, inside the window")
        }
        XCTAssertTrue(land.buttons["saveEvent"].isHittable, "whole, Save within reach")
        XUIDeviceReset()
    }

    /// Screenshots of the iPad's ring popovers, landscape and portrait (set TEST_RUNNER_LULL_SHOTS_DIR).
    @MainActor func testScreenshotsOfTheRingPopovers() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ name: String) { sleep(1); try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        for (o, name) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            XCUIDevice.shared.orientation = o
            let app = try launch(["LULL_RING_FEEDS": "1"])
            tap(app, "ring.entries"); shot("ipad-\(name)-group")
            tap(app, "padPopover.close"); sleep(1)
            tap(app, "ring.sleep"); shot("ipad-\(name)-nap")
            tap(app, "padPopover.close"); sleep(1)
            tap(app, "ring.entry"); shot("ipad-\(name)-editor")
            app.terminate()
        }
        XUIDeviceReset()
    }

    func tap(_ app: XCUIApplication, _ id: String) {
        let el = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(el.waitForExistence(timeout: 8), "\(id) not found")
        el.tap()
    }

    @MainActor func testTheLogSheetIsACentredFormSheet() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["logButton"].tap()
        let tile = app.buttons["tile.sleep"]
        XCTAssertTrue(tile.waitForExistence(timeout: 8))
        XCTAssertLessThan(tile.frame.width, 640, "a form sheet, not a sheet across the whole width")
        XCTAssertGreaterThan(tile.frame.minX, 200)
    }

    @MainActor func testTheLogIsAListWithADetailPaneInLandscape() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["tab.history"].tap()
        let row = app.buttons["logRow.sleep"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["logDetailEmpty"].exists, "nothing picked yet")
        row.tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "the editor opens beside the list")
        XCTAssertTrue(app.buttons["logRow.sleep"].firstMatch.exists, "and the list is still there")
        XCTAssertGreaterThan(app.buttons["saveEvent"].frame.minX, row.frame.maxX - 40)
    }

    /// Crossing the 1000 pt threshold swaps the navigation (rail or bar), not the page: what was typed in Ask is still there.
    @MainActor func testTheAskDraftSurvivesRotatingAcrossTheWideThreshold() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["tab.chat"].tap()
        let input = app.textFields["chatInput"].exists ? app.textFields["chatInput"] : app.textViews["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap(); input.typeText("is he teething")
        XCUIDevice.shared.orientation = .portrait
        app.waitForOrientation(landscape: false)
        app.windows.firstMatch.waitForSettledFrame()
        app.waitUntil(timeout: 5) { app.textFields["chatInput"].exists || app.textViews["chatInput"].exists }
        let again = app.textFields["chatInput"].exists ? app.textFields["chatInput"] : app.textViews["chatInput"]
        XCTAssertTrue(again.waitForExistence(timeout: 8))
        XCTAssertEqual(again.value as? String, "is he teething", "the draft was not reset by the layout change")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.waitForOrientation(landscape: true)
        app.windows.firstMatch.waitForSettledFrame()
        app.waitUntil(timeout: 5) { app.textFields["chatInput"].exists || app.textViews["chatInput"].exists }
        let back = app.textFields["chatInput"].exists ? app.textFields["chatInput"] : app.textViews["chatInput"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        XCTAssertEqual(back.value as? String, "is he teething")
    }

    /// The pane reads the entry by id: deleting it empties the pane (no stale editor).
    @MainActor func testDeletingTheOpenEntryEmptiesTheLogDetailPane() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["tab.history"].tap()
        let row = app.buttons["logRow.sleep"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        // LUL-55: [ × ] [ 🗑 ]  Edit  [ Save ] in the pane's own bar, in reach without scrolling
        let trash = app.buttons["deleteEvent"], save = app.buttons["saveEvent"], cancel = app.buttons["closeEvent"]
        XCTAssertTrue(trash.waitForExistence(timeout: 5)); XCTAssertTrue(trash.isHittable, "no scrolling to reach it")
        XCTAssertTrue(cancel.exists, "the × closes the pane")
        XCTAssertLessThan(cancel.frame.maxX, trash.frame.minX + 1, "× first, the trash beside it")
        XCTAssertLessThan(trash.frame.maxX, save.frame.minX, "opposite Save")
        XCTAssertGreaterThan(trash.frame.minX, row.frame.maxX - 40, "in the detail pane, not over the list")
        trash.tap()
        XCTAssertTrue(app.buttons["confirmDelete"].firstMatch.waitForExistence(timeout: 5), "asks first")
        XCTAssertFalse(app.descendants(matching: .any)["logDetailEmpty"].exists, "nothing deleted yet")
        app.buttons["confirmDelete"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["logDetailEmpty"].waitForExistence(timeout: 5))
    }

    @MainActor func testChatInWideLandscapeHasTheGlancePanelAndPortraitHasLabelsOnTheBar() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["tab.chat"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["chatGlance"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["glance.asleep"].exists)
        XCTAssertTrue(app.textFields["chatInput"].exists || app.textViews["chatInput"].exists)
        XCUIDevice.shared.orientation = .portrait
        app.waitForOrientation(landscape: false)
        XCTAssertTrue(app.descendants(matching: .any)["chatGlance"].waitForNonExistence(timeout: 5), "no glance panel in portrait")
        app.buttons["tab.home"].tap()
        XCTAssertTrue(app.buttons["tab.home"].label == "Home" && app.staticTexts["Home"].waitForExistence(timeout: 5), "labels under the icons of the portrait bar")
    }

    /// Settings beside the rail follows `SettingsPart.usesSplit` (`LayoutMode.hasSecondPane`, threshold 720 pt content width):
    /// - When portrait content width >= 720 pt (11" / 13" iPads), Settings uses the split layout (sections sidebar + detail form)
    ///   starting beside the rail and reaching the window's trailing edge.
    /// - When portrait content width < 720 pt (iPad mini portrait: 744 pt window - 98 pt rail = 646 pt < 720 pt;
    ///   frame-relative `window.maxX - railRight` = 658 pt < 720 pt), Settings stays a single-column `settingsForm` (no split sidebar)
    ///   filling the full content area beside the rail with no width cap (LUL-59).
    @MainActor func testPortraitSettingsFillsTheContentAreaWithNoCap() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch()
        XCTAssertTrue(app.waitForOrientation(landscape: false), "iPad in portrait")
        let window = app.windows.firstMatch.waitForSettledFrame()
        let settingsTab = app.buttons["tab.settings"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 8))
        let railRight = settingsTab.waitForSettledFrame().maxX
        settingsTab.tap()
        // Frame-relative content width beside the left rail; aligns with `LayoutMode.secondPaneMinContent`
        // (`SettingsSplitUITestThreshold.minContentWidth`, 720 pt) across all iPad portrait sizes
        // (iPad mini 658 < 720; 11"/13" iPads 734..946 >= 720).
        let contentWidth = Double(window.maxX - railRight)
        if contentWidth >= SettingsSplitUITestThreshold.minContentWidth {
            let babies = app.buttons["settingsPart.babies"]
            XCTAssertTrue(babies.waitForExistence(timeout: 8), "the sections list: the content area is 720 pt or more")
            XCTAssertGreaterThanOrEqual(babies.frame.minX, railRight - 1)
            let detailForm = app.descendants(matching: .any)["settingsForm"].firstMatch
            XCTAssertTrue(detailForm.waitForExistence(timeout: 5), "the split detail form beside the sections list")
            let detailFrame = detailForm.waitForSettledFrame()
            XCTAssertGreaterThanOrEqual(detailFrame.minX, babies.frame.maxX - 1, "the detail sits beside the sections list")
            // In portrait on 11"/13" iPads the detail pane is 380..592 pt wide (< splitDetail's 720 pt cap),
            // so the detail form reaches the trailing edge of the window.
            XCTAssertGreaterThanOrEqual(detailFrame.maxX, window.maxX - 2, "the split detail reaches the window's trailing edge")
        } else {
            let form = app.descendants(matching: .any)["settingsForm"].firstMatch
            XCTAssertTrue(form.waitForExistence(timeout: 8), "single-column settings form when content area is under 720 pt")
            XCTAssertFalse(app.buttons["settingsPart.babies"].exists, "Settings must not split below the 720 pt content-width threshold")
            let formFrame = form.waitForSettledFrame()
            XCTAssertGreaterThanOrEqual(formFrame.minX, railRight - 1, "single-column settings starts beside the rail, not under it")
            XCTAssertGreaterThanOrEqual(formFrame.maxX, window.maxX - 2, "single-column settings fills the content area with no cap")
        }
    }

    @MainActor func testPortraitPutsTheStatusOnItsOwnRowAboveTheButtons() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch()
        let asleep = app.buttons["btn.asleep"], status = app.descendants(matching: .any)["statusCard"].firstMatch
        XCTAssertTrue(asleep.waitForExistence(timeout: 8))
        let headline = app.staticTexts["headline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(asleep.frame.minY, headline.frame.maxY - 1, "the buttons are on their own row below the status")
        XCTAssertLessThan(asleep.frame.minX, headline.frame.minX + 60, "not beside it")
        _ = status
    }

    /// The glance panel has Home's pair while asleep (Stirring and Awake) and Stirring opens the stir card.
    @MainActor func testTheGlanceHasStirringAndAwakeWhileAsleep() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["btn.asleep"].tap(); app.buttons["confirm.asleep"].tap()
        XCTAssertTrue(app.staticTexts["Asleep"].waitForExistence(timeout: 8))
        app.buttons["tab.chat"].tap()
        let stirring = app.buttons["glance.stirring"]
        XCTAssertTrue(stirring.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["glance.awake"].exists)
        // wait out the 15 s lock after the sleep change, like the Home buttons
        let deadline = Date().addingTimeInterval(16)
        while !stirring.isEnabled && Date() < deadline { usleep(200_000) }
        stirring.tap()
        XCTAssertTrue(app.staticTexts["stir.question"].waitForExistence(timeout: 5), "the stirring card opens from the glance")
    }

    /// Screenshot of Chat in landscape while a pull runs: the glance ring has the planning light (set TEST_RUNNER_LULL_SHOTS_DIR).
    @MainActor func testScreenshotOfTheGlancePlanningLight() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["LULL_SLOW_PULL": "90"])
        XCTAssertTrue(app.buttons["tab.chat"].waitForExistence(timeout: 8))
        app.buttons["tab.chat"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["chatGlance"].waitForExistence(timeout: 5))
        sleep(1)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/planning-ipad-glance.png"))
        sleep(12)   // time for a screenshot from outside (simctl io), which keeps the landscape frame
    }

    /// In wide landscape the Log's list sits beside the rail, not under it: its chip, its rows and the switch toast are all clear of it.
    @MainActor func testTheLogListAndItsChipAreBesideTheRail() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["LULL_BABIES": "2"])
        app.buttons["tab.history"].tap()
        let row = app.buttons["logRow.sleep"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let railEdge = app.buttons["tab.home"].frame.maxX
        XCTAssertGreaterThanOrEqual(row.frame.minX, railEdge - 1, "the rows are beside the rail")
        XCTAssertLessThan(row.frame.minX, railEdge + 60, "and not far from it: row \(row.frame.minX), rail \(railEdge)")
        let chip = app.buttons.matching(identifier: "babyChip").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(chip)
        XCTAssertGreaterThanOrEqual(chip?.frame.minX ?? 0, railEdge - 1, "the chip is beside the rail")
        XUIDeviceReset()
    }

    func XUIDeviceReset() { XCUIDevice.shared.orientation = .portrait }

    /// Wide landscape: sections on the left, the selected one's detail on the right.
    @MainActor func testSettingsIsASplitViewInWideLandscape() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["tab.settings"].tap()
        let babies = app.buttons["settingsPart.babies"]
        XCTAssertTrue(babies.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["settingsPart.modelKey"].exists && app.buttons["settingsPart.notifications"].exists && app.buttons["settingsPart.account"].exists)
        XCTAssertFalse(app.buttons["signOut"].exists, "only the selected section's detail shows")
        app.buttons["settingsPart.modelKey"].tap()
        let key = app.descendants(matching: .any)["keyRow"].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["modelPicker"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(key.frame.minX, babies.frame.maxX - 1, "the detail is to the right of the sections")
        XCTAssertFalse(app.buttons["settingsPart.night"].exists, "night mode is gone")
        XCTAssertTrue((280...345).contains(babies.frame.width), "the section list is about 340 points wide, not \(babies.frame.width)")
        app.buttons["settingsPart.account"].tap()
        XCTAssertTrue(app.buttons["signOut"].waitForExistence(timeout: 5))
    }

    /// Settings splits into sections sidebar + detail pane when content width >= 720 pt (`SettingsPart.usesSplit`).
    /// - When portrait content width >= 720 pt (11" / 13" iPads), verifies the split sidebar sections directly in portrait.
    /// - When portrait content width < 720 pt (iPad mini portrait: 744 pt - 98 pt rail = 646 pt < 720 pt;
    ///   `window.maxX - railRight` = 658 pt < 720 pt), verifies the single-column `settingsForm` shows Settings sections inline,
    ///   then rotates to landscape (1133 pt - 98 pt rail = 1035 pt >= 720 pt) and asserts the exact same split sidebar assertions (LUL-59).
    @MainActor func testPortraitSettingsShowsTheSectionsAndTheDetail() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try launch()
        XCTAssertTrue(app.waitForOrientation(landscape: false), "iPad in portrait")
        let window = app.windows.firstMatch.waitForSettledFrame()
        let settingsTab = app.buttons["tab.settings"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 8))
        let railRight = settingsTab.waitForSettledFrame().maxX
        settingsTab.tap()
        // Frame-relative content width beside the left rail; aligns with `LayoutMode.secondPaneMinContent`
        // (`SettingsSplitUITestThreshold.minContentWidth`, 720 pt) across all iPad portrait sizes
        // (iPad mini 658 < 720; 11"/13" iPads 734..946 >= 720).
        let contentWidth = Double(window.maxX - railRight)
        if contentWidth >= SettingsSplitUITestThreshold.minContentWidth {
            XCTAssertTrue(app.buttons["settingsPart.babies"].waitForExistence(timeout: 8), "sections on the left")
            XCTAssertTrue(app.buttons["settingsPart.model"].exists || app.buttons["settingsPart.account"].exists)
        } else {
            let form = app.descendants(matching: .any)["settingsForm"].firstMatch
            XCTAssertTrue(form.waitForExistence(timeout: 8), "single-column settings form when content area is under 720 pt")
            XCTAssertFalse(app.buttons["settingsPart.babies"].exists, "Settings must not split below the 720 pt content-width threshold")
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "single-column Settings navigation title")
            XCTAssertTrue(app.descendants(matching: .any)["settingsSection.babies"].firstMatch.waitForExistence(timeout: 5), "Babies section header in single column")
            XCTAssertTrue(app.buttons["addBaby"].waitForExistence(timeout: 5), "Babies section content inline in single column")
            XCTAssertTrue(app.descendants(matching: .any)["settingsSection.statsSettings"].firstMatch.waitForExistence(timeout: 5), "Stats section header in single column")

            // Single-column Settings pushes detail pages via NavigationLink (`keyRow` -> `keyPage`) and pops back to the list.
            let keyRow = app.descendants(matching: .any)["keyRow"].firstMatch
            for _ in 0..<8 where !(keyRow.exists && keyRow.isHittable) { form.swipeUp(velocity: .slow) }
            XCTAssertTrue(keyRow.exists && keyRow.isHittable, "OpenRouter key row reachable in single-column Settings")
            keyRow.tap()
            let keyNavBar = app.navigationBars["OpenRouter key"]
            let debugLink = app.descendants(matching: .any)["debugLink"].firstMatch
            XCTAssertTrue(keyNavBar.waitForExistence(timeout: 5), "tapping keyRow pushes the OpenRouter key detail page")
            XCTAssertTrue(app.buttons["keyCardOpen"].waitForExistence(timeout: 5), "Change key shown on OpenRouter key detail page")
            XCTAssertTrue(debugLink.waitForExistence(timeout: 5), "Debug link shown on OpenRouter key detail page")
            let back = keyNavBar.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: 5), "Back button on OpenRouter key detail page")
            back.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Back returns to single-column Settings")
            XCTAssertTrue(form.waitForExistence(timeout: 5), "single-column Settings form visible after Back")
            XCTAssertTrue(debugLink.waitForNonExistence(timeout: 5), "pushed detail page is dismissed after Back")

            // Rotate to landscape where iPad mini content width is 1035 pt (>= 720 pt) and assert the exact split sidebar + detail.
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(app.waitForOrientation(landscape: true), "iPad mini rotated to landscape")
            app.windows.firstMatch.waitForSettledFrame()
            let babies = app.buttons["settingsPart.babies"]
            XCTAssertTrue(babies.waitForExistence(timeout: 8), "sections on the left in landscape split")
            XCTAssertTrue(app.buttons["settingsPart.model"].exists || app.buttons["settingsPart.account"].exists)
            let detailHeading = app.staticTexts["settingsDetailHeading"]
            XCTAssertTrue(detailHeading.waitForExistence(timeout: 5), "split detail heading beside the sections list")
            XCTAssertGreaterThan(detailHeading.frame.minX, babies.frame.maxX - 1, "split detail sits to the right of the sections list")
        }
    }

    /// A page pushed from the detail (Debug: last 50 calls) stays in the detail column; the sections stay on the left. The detail form is at most 720 pt wide.
    @MainActor func testPushedPagesStayInTheDetailColumnAndTheFormIsCapped() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["tab.settings"].tap()
        app.buttons["settingsPart.modelKey"].tap()
        let key = app.descendants(matching: .any)["keyRow"].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        XCTAssertLessThanOrEqual(key.frame.width, 725, "the detail form is capped at 720 pt")
        let sidebar = app.buttons["settingsPart.babies"]
        key.tap()
        XCTAssertTrue(app.descendants(matching: .any)["debugLink"].firstMatch.waitForExistence(timeout: 5))
        app.descendants(matching: .any)["debugLink"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(sidebar.exists && sidebar.isHittable, "the sections are still there: the push did not cover them")
        XCTAssertFalse(key.exists, "the detail now shows the pushed page")
        sidebar.tap()   // switching sections drops the pushed page: the babies list shows
        XCTAssertTrue(app.buttons["addBaby"].waitForExistence(timeout: 5), "Babies, not the pushed Debug page")
        XCTAssertFalse(app.navigationBars["Debug"].exists)
    }

    /// Screenshots of Home offline, portrait and landscape (set TEST_RUNNER_LULL_SHOTS_DIR).
    @MainActor func testScreenshotsOfTheOfflineLine() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for (o, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = o
            let app = try launch(["LULL_OFFLINE": "1"])
            XCTAssertTrue(app.descendants(matching: .any)["staleLine"].firstMatch.waitForExistence(timeout: 10), name)
            sleep(1)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/ipad-offline-\(name).png"))
            app.terminate()
        }
    }

    /// History's week row on the iPad: the day chips, the calendar as a 380 pt popover on its button, and an empty day's add, in both orientations.
    @MainActor func testTheWeekRowAndCalendarPopoverInBothOrientations() throws {
        for o in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = o
            let app = try launch()
            app.buttons["tab.history"].tap()
            let title = app.staticTexts["dayTitle"]
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            XCTAssertEqual(title.label, "Tuesday 8 December")
            if o == .portrait {
                // fills the content area beside the rail: no centred cap
                let row = app.otherElements["weekRow"].firstMatch
                XCTAssertGreaterThanOrEqual(row.frame.minX, app.buttons["tab.history"].frame.maxX - 1)
            }
            let button = app.buttons["weekCalendar"]
            button.tap()
            let today = app.buttons["calDay.2026-12-08"]
            XCTAssertTrue(today.waitForExistence(timeout: 5))
            let popover = app.popovers.firstMatch
            XCTAssertTrue(popover.exists, "a popover, not a sheet (\(o.rawValue))")
            XCTAssertEqual(popover.frame.width, 380, accuracy: 30)
            XCTAssertLessThan(abs(popover.frame.midX - button.frame.midX), popover.frame.width / 2, "on its button")
            XCTAssertGreaterThan(popover.frame.minY, button.frame.minY, "under it")
            app.buttons["calDay.2026-12-03"].tap()
            XCTAssertEqual(app.staticTexts["dayTitle"].label, "Thursday 3 December")
            let add = app.buttons["addForDay"]
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            add.tap()
            XCTAssertTrue(app.buttons["tile.diaper"].waitForExistence(timeout: 5), "the Log sheet opens")
            app.buttons["tile.diaper"].tap(); app.buttons["diaper.wet"].tap()
            XCTAssertTrue(app.buttons["logRow.diaper"].waitForExistence(timeout: 5), "logged on Thursday")
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    /// Stirring is a form sheet on the iPad, the same as the other buttons: nothing is cropped, in either orientation.
    @MainActor func testStirringIsANotCroppedModalInBothOrientations() throws {
        for o in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = o
            let app = try launch()
            app.buttons["btn.asleep"].tap(); app.buttons["confirm.asleep"].tap()
            let stirring = app.buttons["btn.stirring"]
            XCTAssertTrue(stirring.waitForExistence(timeout: 8))
            let deadline = Date().addingTimeInterval(16)
            while !stirring.isEnabled && Date() < deadline { usleep(200_000) }
            stirring.tap()
            XCTAssertTrue(app.otherElements["card.stir"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.popovers.firstMatch.exists, "not a popover")
            let window = app.windows.firstMatch.frame
            for id in ["start.minus5", "stirDetail.crying", "stirDetail.hungry_cues", "stir.log"] {
                let e = app.buttons[id].firstMatch
                XCTAssertTrue(e.exists, id)
                XCTAssertTrue(window.contains(e.frame), "\(id) is on screen (\(o.rawValue)): \(e.frame)")
                XCTAssertTrue(e.isHittable, id)
            }
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    /// iPad portrait: one column with the feed scrolling below, no pages. Landscape keeps the feed in its column and has no dots.
    @MainActor func testPortraitScrollsToTheFeedAndLandscapeKeepsTheColumn() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch()
        XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["pageDots"].exists, "no pages")
        XCTAssertFalse(app.staticTexts["Today"].exists, "no Today heading")
        let feed = app.descendants(matching: .any)["todayTimeline"].firstMatch
        for _ in 0..<6 where !feed.isHittable { app.descendants(matching: .any)["homeScroll"].firstMatch.swipeUp() }
        XCTAssertTrue(feed.waitForExistence(timeout: 5)); XCTAssertTrue(feed.isHittable, "feed frame \(feed.frame) window \(app.windows.firstMatch.frame)")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.descendants(matching: .any)["todayTimeline"].firstMatch.waitForExistence(timeout: 8), "the column shows the feed")
        XCTAssertFalse(app.descendants(matching: .any)["pageDots"].exists, "one page in wide landscape")
        XCTAssertFalse(app.staticTexts["Today"].exists)
    }

    /// Stirring from Chat's glance on the iPad opens the same card, and −5 then Log records a stir 5 minutes ago.
    @MainActor func testStirringFromTheGlanceLogsAtThePickedTime() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()   // 2:10 PM
        app.buttons["btn.asleep"].tap()
        app.buttons["start.minus5"].tap(); app.buttons["start.minus5"].tap()
        app.buttons["confirm.asleep"].tap()
        app.buttons["tab.chat"].tap()
        let stirring = app.buttons["glance.stirring"]
        XCTAssertTrue(stirring.waitForExistence(timeout: 8))
        let deadline = Date().addingTimeInterval(16)
        while !stirring.isEnabled && Date() < deadline { usleep(200_000) }
        stirring.tap()
        XCTAssertTrue(app.otherElements["card.stir"].waitForExistence(timeout: 5))
        app.buttons["start.minus5"].tap()
        app.buttons["stir.log"].tap()
        app.buttons["tab.history"].tap()
        let row = app.buttons.matching(identifier: "logRow.stir").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("2:05 PM"), row.label)
        XCUIDevice.shared.orientation = .portrait
    }

    /// The iPad's two columns have serif headings and the section rows have chevrons.
    @MainActor func testSettingsColumnsHaveHeadingsAndTheRowsHaveChevrons() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch()
        app.buttons["tab.settings"].tap()
        XCTAssertTrue(app.staticTexts["settingsHeading"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["settingsHeading"].label, "Settings")
        XCTAssertEqual(app.staticTexts["settingsDetailHeading"].label, "Babies")
        app.buttons["settingsPart.notifications"].tap()
        XCTAssertEqual(app.staticTexts["settingsDetailHeading"].label, "Notifications", "the detail heading follows the section")
        for p in ["babies", "modelKey", "notifications", "account"] {
            XCTAssertTrue(app.images["settingsChevron.\(p)"].exists, "chevron on \(p)")
        }
    }

    /// Wide landscape has no pager: a drag on the question card still skips it (the SwiftUI drag is the fallback).
    @MainActor func testSwipingTheQuestionCardSkipsItInWideLandscape() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["LULL_QUESTION": "1"])
        let card = app.descendants(matching: .any)["questionCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let first = card.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|")
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2)).press(forDuration: 0.1, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)))
        let now = app.descendants(matching: .any)["questionCard"].firstMatch
        let nowText = now.exists ? now.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|") : ""
        XCTAssertNotEqual(nowText, first, "the question was skipped")
    }

    /// Two cards one after the other (the first answered) still skip by a drag: the pager's pan is not stacked per card.
    @MainActor func testTheQuestionCardStillSwipesAfterItHasBeenAnsweredOnce() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["LULL_QUESTION": "1"])
        let card = app.descendants(matching: .any)["questionCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        for _ in 0..<2 {
            guard card.exists else { break }
            let before = card.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|")
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2)).press(forDuration: 0.1, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)))
            app.waitUntil(timeout: 3) {
                !card.exists || card.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|") != before
            }
        }
        XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.frame.minX >= -1, "the page never turned")
    }

    /// The iPad's group popover rows say who logged each entry and show its note.
    @MainActor func testTheIPadGroupPopoverShowsWhoLoggedItAndTheNote() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["LULL_RING_FEEDS": "1", "LULL_PARTNER": "1"])
        let group = app.descendants(matching: .any)["ring.entries"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        group.tap()
        let rows = app.descendants(matching: .any).matching(identifier: "padGroup.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.element(boundBy: 2).label.contains("Took it slowly, burped twice"), rows.element(boundBy: 2).label)
        XCTAssertTrue(rows.element(boundBy: 2).label.contains("Sam"), rows.element(boundBy: 2).label)
        XCTAssertFalse(rows.element(boundBy: 3).label.contains("Logged by"), "your own entry: no name")
        XCUIDevice.shared.orientation = .portrait
    }

    /// Leaving the chat tab just after a send ends the kept focus: the keyboard does not come back over Home. (Coming back to the chat
    /// tab, the system gives the field its focus back, as it was left.)
    @MainActor func testLeavingTheChatTabJustAfterASendEndsTheKeptFocus() throws {
        XCUIDevice.shared.orientation = .landscapeLeft   // the rail stays while the keyboard is up
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try launch()
        app.buttons["tab.chat"].tap()
        let field = app.textFields["chatInput"].exists ? app.textFields["chatInput"] : app.textViews["chatInput"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap(); field.typeText("quick one")
        app.buttons["chatSend"].tap()
        app.buttons["tab.home"].tap()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
        sleep(3)
        XCTAssertEqual(app.keyboards.count, 0, "no keyboard on Home")
    }

    /// A portrait 11 inch iPad has a full-width ring in one column, not a 318 pt ring beside the 340 pt pane.
    @MainActor func testPortraitElevenInchHomeHasOneColumnWithAFullRing() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch()
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 10))
        let window = app.windows.firstMatch.frame
        if window.width < 900 {   // the 11 inch: 834 less the rail is under Home's two-pane threshold
            XCTAssertGreaterThan(ring.frame.width, 450, "a real ring, \(ring.frame.width)")
            XCTAssertFalse(app.descendants(matching: .any)["pageDots"].exists)
        }
    }

    /// Chat lines stay at a readable length: the model's text is at most 640 pt wide.
    @MainActor func testChatLinesStayAtAReadableMeasure() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["LULL_SEED_CHAT": "wide"])
        app.buttons["tab.chat"].tap()
        let model = app.staticTexts["modelText"].firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(model.frame.width, 641, "the model's text keeps to the measure (\(model.frame.width))")
        XCTAssertGreaterThan(model.frame.width, 400, "and uses it")
        let mine = app.staticTexts["parentText"].firstMatch
        XCTAssertLessThanOrEqual(mine.frame.width, 641)
        XCTAssertGreaterThan(mine.frame.maxX, model.frame.maxX - 80, "the parent's bubble is at the right of the same measure")
    }
}
