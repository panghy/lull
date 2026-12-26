import XCTest

final class SettingsUITests: LullUITestCase {
    /// Your name, in Settings → Account: saved on Done; an empty name is refused on the phone.
    @MainActor func testYourNameIsSavedInSettings() {
        let app = launch()
        tap(app, "tab.settings")
        // Account is near the end of Settings (under Subscription since #197, and Notifications' Live Activities since #220): scroll to it
        let field = settingsRow(app, "yourName")
        // the family's name for this phone (the mock's "Clement"), replaced
        let deadline = Date().addingTimeInterval(5)
        while (field.value as? String) != "Clement" && Date() < deadline { usleep(50_000) }
        XCTAssertEqual(field.value as? String, "Clement", "the name the family knows")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()   // the cursor at the end
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + "Alex\n")
        XCTAssertTrue(app.descendants(matching: .any)["yourNameSaved"].waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Alex")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()   // the cursor at the end
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "\n")
        XCTAssertTrue(app.staticTexts["yourNameError"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["yourNameError"].label, "Add your name.")
    }

    @MainActor func testSettingsTurnsOnTheBottleReminderAndChoosesHowEarly() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1"])
        tap(app, "tab.settings")
        let toggle = app.switches["prepare.toggle"]
        for _ in 0..<5 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable, "in Notifications")
        XCTAssertEqual(toggle.value as? String, "0", "off until turned on")
        XCTAssertFalse(app.buttons["prepare.lead"].exists, "How early shows once it is on")
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        let lead = app.buttons["prepare.lead"]
        // the list is lazy: the new row may be just below the screen until scrolled to
        for _ in 0..<3 where !(lead.waitForExistence(timeout: 1) && lead.isHittable) { app.swipeUp() }
        XCTAssertTrue(lead.waitForExistence(timeout: 3))
        XCTAssertTrue(lead.label.contains("15 min"), "15 minutes by default: \(lead.label)")
        lead.tap()
        for m in [5, 10, 15, 20, 30, 45] { XCTAssertTrue(app.buttons["\(m) min"].waitForExistence(timeout: 2), "\(m) min") }
        app.buttons["30 min"].tap()
        XCTAssertTrue(app.buttons["prepare.lead"].label.contains("30 min"), app.buttons["prepare.lead"].label)
    }

    /// Settings has no inline text field now (the model search and the key card are sheets), but the page must never be a dead end:
    /// type in the model search, close it, check the title and the bar, go Home.
    @MainActor func testSettingsFieldKeyboardAndTabBar() {
        let app = launch()
        tap(app, "tab.settings")
        settingsRow(app, "modelPicker").tap()   // below Babies, Stats and Subscription since #197: scroll to it
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap(); search.typeText("abc")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.keyboards.buttons["Search"].tap()   // the keyboard's own key closes it
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard goes")
        // the search field's own close button (the phone shows one; an iPad form sheet may not), then the sheet's Cancel
        let close = app.buttons["Close"].firstMatch
        if UIDevice.current.userInterfaceIdiom == .pad {
            if close.waitForExistence(timeout: 2) { close.tap() }
        } else {
            XCTAssertTrue(close.waitForExistence(timeout: 2), "the phone's sheet has Close")
            close.tap()
        }
        tap(app, "modelPickerCancel")
        XCTAssertTrue(app.buttons["modelPicker"].waitForExistence(timeout: 5), "back on Settings")
        let homeTab = app.buttons["tab.home"]
        XCTAssertTrue(homeTab.waitForExistence(timeout: 5))
        let hittable = NSPredicate(format: "isHittable == true")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: homeTab)], timeout: 8), .completed, "tab bar is back")
        // The title stays below the status bar, and the bar takes us Home.
        let title = app.navigationBars["Settings"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            // a Dynamic Island phone (tall screen) has a 50 pt status area, the SE a 20 pt one; an iPad has neither
            let statusArea: Double = app.windows.firstMatch.frame.height >= 800 ? 40 : 18
            XCTAssertGreaterThan(title.frame.minY, statusArea, "the Settings bar runs under the status bar")
        }
        tap(app, "tab.home")
        XCTAssertTrue(app.descendants(matching: .any)["btn.asleep"].waitForExistence(timeout: 5))
    }

    // MARK: Settings has one key card

    /// The four sections in one list (phone), each with its header, and the account's warning under Delete account.
    @MainActor func testSettingsHasTheFourSectionsAndTheDeleteWarning() {
        let app = launch()
        tap(app, "tab.settings")
        XCTAssertTrue(settingsOpened(app))
        // no night mode, and no explanatory footer under the babies: it only speaks at the 8-baby limit (from
        // testSettingsHasNoNightModeAndNoBabiesFootnote, LUL-62 P9; NightModeRemovedTests.testTheOldNightSettingsAreRemoved too)
        XCTAssertFalse(app.descendants(matching: .any)["nightMode"].exists, "no night mode picker")
        XCTAssertFalse(app.staticTexts["Night"].exists, "no Night section")
        XCTAssertFalse(app.descendants(matching: .any)["babiesFootnote"].exists, "no footer under the babies")
        XCTAssertFalse(app.staticTexts["Each baby has a separate plan, log and chat. Up to 8 babies."].exists)
        let heads = ["babies", "modelKey", "notifications", "account"]
        var seen = Set<String>()
        for _ in 0..<14 {
            for h in heads where !seen.contains(h) && app.descendants(matching: .any)["settingsSection.\(h)"].exists { seen.insert(h) }
            if !seen.contains("reasoningLabel") && app.staticTexts["How hard it thinks"].exists { seen.insert("reasoningLabel") }
            if seen.count == heads.count + 1 { break }
            app.swipeUp()
        }
        for h in heads + ["reasoningLabel"] { XCTAssertTrue(seen.contains(h), "\(h) was in the list") }
        let note = app.staticTexts["accountFootnote"]
        let barTop = app.buttons["tab.settings"].frame.minY
        for _ in 0..<12 {
            if note.exists && !note.frame.isEmpty && note.frame.maxY <= barTop { break }
            app.swipeUp()
        }
        XCTAssertTrue(note.exists, "the warning is under Delete account")
        XCTAssertLessThanOrEqual(note.frame.maxY, app.buttons["tab.settings"].frame.minY, "the warning clears the bar too")
        XCTAssertGreaterThan(note.frame.minY, app.buttons["deleteAccount"].frame.maxY - 1, "and sits under the button")
    }

    // MARK: Settings cleanup

    /// Delete account can be scrolled fully above the floating tab bar (the SE's short screen is the hard case).
    @MainActor func testDeleteAccountScrollsAboveTheTabBar() {
        let app = launch()
        tap(app, "tab.settings")
        let del = app.buttons["deleteAccount"]
        XCTAssertTrue(settingsOpened(app))
        var n = 0
        while !del.isHittable && n < 12 { app.swipeUp(); n += 1 }
        XCTAssertTrue(del.isHittable, "Delete account can be reached")
        let bar = app.buttons["tab.settings"].frame
        // at the end of the list the row clears the bar; scroll again to settle
        app.swipeUp(); app.swipeUp()
        XCTAssertLessThanOrEqual(del.frame.maxY, bar.minY, "Delete account is fully above the tab bar: row \(del.frame), bar \(bar)")
    }

    // MARK: Settings polish

    /// A stale plan: after two failed pulls in a row, "Plan not refreshed · Try again" under the status (VoiceOver: "Try again", hint
    /// "Refreshes the plan"). Once the pulls work, Try again pulls and asks for a new plan (the server's is shifted): the first call fails
    /// (a model timeout) and the note says so; the second works and the line goes.
    @MainActor func testTryAgainOnAStalePlanFailsThenRefreshes() {
        let app = launch(extra: ["LULL_STALE_PLAN": "1", "LULL_REPLAN_FAIL": "1", "LULL_REPLAN_DELAY": "1"])
        let retry = app.buttons["staleTryAgain"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15), "two pulls failed: the plan is stale")
        XCTAssertEqual(retry.label, "Try again", "Voice Control: Tap Try again")
        retry.tap()
        let note = app.staticTexts["replanNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 15), "the re-plan failed")
        XCTAssertTrue(note.label.hasPrefix("Still couldn't refresh"), note.label)
        XCTAssertTrue(app.buttons["staleTryAgain"].exists, "still stale: Try again stays")
        sleep(3)   // past the debounce
        app.buttons["staleTryAgain"].tap()
        let line = app.descendants(matching: .any)["staleLine"].firstMatch
        let deadline = Date().addingTimeInterval(15)
        while line.exists && Date() < deadline { usleep(50_000) }
        XCTAssertFalse(line.exists, "a new plan: the line goes")
        XCTAssertFalse(app.staticTexts["replanNote"].exists)
    }

    /// Pull to refresh on a stale plan re-plans too.
    @MainActor func testPullToRefreshOnAStalePlanRefreshesIt() {
        let app = launch(extra: ["LULL_STALE_PLAN": "1"])
        XCTAssertTrue(app.buttons["staleTryAgain"].waitForExistence(timeout: 15))
        let scroll = app.scrollViews["homeScroll"].firstMatch
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        let line = app.descendants(matching: .any)["staleLine"].firstMatch
        let deadline = Date().addingTimeInterval(15)
        while line.exists && Date() < deadline { usleep(50_000) }
        XCTAssertFalse(line.exists, "the pull re-planned: the line goes")
    }
}
