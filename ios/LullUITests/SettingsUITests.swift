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

    // MARK: LUL-190 AX5 Day boundary vertical stack

    /// LUL-190: at AX5 accessibility text size, Settings → Stats "Day boundary" stacks vertically (label on top,
    /// picker value below) with aligned leading edge and full row width so neither wraps mid-word or clips, and the
    /// picker stays reachable and interactive.
    @MainActor func testDayBoundaryRowStacksVerticallyAtAX5WithoutMidWordWrapping() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment = [
            "LULL_MOCK": "1",
            "LULL_NOW": "2026-12-08T14:10",
            "LULL_UITEST_NO_ANIM": "1",
            "LULL_STATS_RESET": "1",
        ]
        app.launch()

        tap(app, "tab.settings")
        XCTAssertTrue(settingsOpened(app), "Settings opened at AX5")

        let form = app.descendants(matching: .any)["settingsForm"].firstMatch
        let label = app.staticTexts["Day boundary"].firstMatch
        let picker = app.descendants(matching: .any)["stats.boundary"].firstMatch
        let window = app.windows.firstMatch.frame
        let settingsTab = app.buttons["tab.settings"].firstMatch
        let bottomLimit: CGFloat = (settingsTab.exists && !settingsTab.frame.isEmpty && settingsTab.frame.minY > window.height * 0.75)
            ? settingsTab.frame.minY - 8
            : window.maxY - 8

        for _ in 0..<8 {
            if label.exists, picker.exists, !label.frame.isEmpty, !picker.frame.isEmpty,
               label.frame.minY >= window.minY + 44, picker.isHittable, picker.frame.maxY <= bottomLimit {
                break
            }
            (form.exists ? form : app).swipeUp(velocity: .slow)
        }

        XCTAssertTrue(label.waitForExistence(timeout: 5), "Day boundary label exists in Settings at AX5")
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "Day boundary picker (stats.boundary) exists in Settings at AX5")
        XCTAssertTrue(picker.isHittable, "Day boundary picker is reachable and hittable at AX5")

        let labelFrame = label.waitForSettledFrame()
        let pickerFrame = picker.waitForSettledFrame()

        XCTAssertFalse(labelFrame.isEmpty, "Day boundary label has non-empty frame")
        XCTAssertFalse(pickerFrame.isEmpty, "Day boundary picker has non-empty frame")
        XCTAssertGreaterThanOrEqual(
            labelFrame.height,
            35,
            "Settings must actually render at AX5 text size (not default ~20 pt): label=\(labelFrame)"
        )
        XCTAssertGreaterThanOrEqual(
            pickerFrame.height,
            44,
            "Day boundary picker must meet 44 pt minimum hit target at AX5: picker=\(pickerFrame)"
        )
        XCTAssertLessThanOrEqual(labelFrame.maxX, window.maxX + 1, "Day boundary label stays inside screen: \(labelFrame) vs \(window)")
        XCTAssertLessThanOrEqual(pickerFrame.maxX, window.maxX + 1, "Day boundary picker stays inside screen: \(pickerFrame) vs \(window)")

        // Stacked vertically: picker value sits below the label, aligned flush with its leading edge.
        XCTAssertGreaterThanOrEqual(
            pickerFrame.minY,
            labelFrame.maxY - 2,
            "Day boundary picker must stack below label at AX5 instead of side-by-side: label=\(labelFrame), picker=\(pickerFrame)"
        )
        XCTAssertEqual(
            pickerFrame.minX,
            labelFrame.minX,
            accuracy: 4,
            "Day boundary picker must align flush with the label's leading edge at AX5: label=\(labelFrame), picker=\(pickerFrame)"
        )

        // Full row width prevents narrow-column mid-word wrapping ("Day / boun / dary", "...gh / t to / mi / dni...").
        XCTAssertGreaterThanOrEqual(
            labelFrame.width,
            190,
            "Day boundary label must be wide enough for whole words without mid-word wrapping: \(labelFrame)"
        )
        XCTAssertGreaterThanOrEqual(
            pickerFrame.width,
            200,
            "Day boundary picker must be wide enough for whole words without mid-word wrapping: \(pickerFrame)"
        )

        let initialText = [picker.label, (picker.value as? String) ?? ""].joined(separator: " ")
        XCTAssertTrue(
            initialText.contains("Midnight to midnight") || app.buttons["Midnight to midnight"].exists,
            "Day boundary picker exposes full default option at AX5: label=\(picker.label), value=\(String(describing: picker.value))"
        )

        // Interactive check at AX5: opening the menu and selecting "Wake to wake" updates the setting cleanly.
        picker.tap()
        let wakeButton = app.buttons["Wake to wake"].firstMatch
        let wakeText = app.staticTexts["Wake to wake"].firstMatch
        let wakeOption: XCUIElement
        if wakeButton.waitForExistence(timeout: 3) {
            wakeOption = wakeButton
        } else {
            XCTAssertTrue(wakeText.waitForExistence(timeout: 3), "Day boundary picker menu opens at AX5 with 'Wake to wake'")
            wakeOption = wakeText
        }
        wakeOption.tap()

        XCTAssertTrue(
            app.waitUntil(timeout: 4) {
                let text = [picker.label, (picker.value as? String) ?? ""].joined(separator: " ")
                return text.contains("Wake to wake")
                    || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'A day runs from the morning wake-up'")).firstMatch.exists
            },
            "Selecting 'Wake to wake' updates Day boundary at AX5: label=\(picker.label), value=\(String(describing: picker.value))"
        )

        // Restore default option so subsequent tests start cleanly.
        if !picker.isHittable { (form.exists ? form : app).swipeUp(velocity: .slow) }
        picker.tap()
        let midnightButton = app.buttons["Midnight to midnight"].firstMatch
        let midnightText = app.staticTexts["Midnight to midnight"].firstMatch
        let midnightOption: XCUIElement
        if midnightButton.waitForExistence(timeout: 3) {
            midnightOption = midnightButton
        } else {
            XCTAssertTrue(midnightText.waitForExistence(timeout: 3), "Day boundary picker menu re-opens at AX5 with 'Midnight to midnight'")
            midnightOption = midnightText
        }
        midnightOption.tap()

        XCTAssertTrue(
            app.waitUntil(timeout: 4) {
                let text = [picker.label, (picker.value as? String) ?? ""].joined(separator: " ")
                return text.contains("Midnight to midnight")
                    || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'A day runs from midnight to midnight'")).firstMatch.exists
            },
            "Restoring 'Midnight to midnight' updates Day boundary at AX5: label=\(picker.label), value=\(String(describing: picker.value))"
        )
    }

    // MARK: LUL-192 Settings keeps BYOK; Home & Chat hide BYOK

    @MainActor func testSettingsSubscriptionKeepsBYOKInPlanPickerSheet() {
        let app = launch(now: "2027-01-01T14:10", extra: ["LULL_TIER": "free"])
        tap(app, "tab.settings")
        settingsRow(app, "subscription.subscribe").tap()

        XCTAssertTrue(exists(app, "planPicker.standard"), "Settings Subscribe opens PlanPickerSheet")
        let byok = app.descendants(matching: .any)["planPicker.byok"].firstMatch
        for _ in 0..<3 where !(byok.exists && byok.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(byok.waitForExistence(timeout: 5), "Settings PlanPickerSheet must keep planPicker.byok visible")
        XCTAssertTrue(byok.isHittable, "Settings PlanPickerSheet BYOK link must be tappable")

        byok.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["planPicker.standard"].firstMatch.waitForNonExistence(timeout: 8),
            "Tapping BYOK in Settings PlanPickerSheet completes purchase and dismisses sheet"
        )
        let statusRow = app.descendants(matching: .any)["subscription.statusRow"].firstMatch
        for _ in 0..<4 where !(statusRow.exists && statusRow.isHittable) { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(statusRow.waitForExistence(timeout: 5), "Settings Subscription statusRow is visible after BYOK purchase")
        XCTAssertTrue(
            app.waitUntil(timeout: 5) { statusRow.label.contains("Lull BYOK") },
            "Settings Subscription updates to Lull BYOK after BYOK purchase: \(statusRow.label)"
        )
    }

    @MainActor func testHomeAndChatPlanPickerSheetsHideBYOK() {
        let app = launch(now: "2027-01-01T14:10", extra: ["LULL_TIER": "free"])

        // Home → PlanPickerSheet hides BYOK and shows polished CTA + billing line.
        let homeResume = app.descendants(matching: .any)["homeResumeAI"].firstMatch
        for _ in 0..<4 where !(homeResume.exists && homeResume.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(homeResume.waitForExistence(timeout: 8), "Home free-mode Resume AI pill exists")
        homeResume.tap()
        XCTAssertTrue(exists(app, "planPicker.standard"), "Home opens PlanPickerSheet")
        XCTAssertEqual(app.buttons["planPicker.subscribe"].firstMatch.label, "Try Standard free for 7 days")
        XCTAssertTrue(app.staticTexts["planPicker.billingLine"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(
            app.descendants(matching: .any)["planPicker.byok"].firstMatch.exists,
            "Home PlanPickerSheet must NOT show planPicker.byok"
        )
        tap(app, "planPicker.close")
        XCTAssertTrue(app.descendants(matching: .any)["planPicker.standard"].firstMatch.waitForNonExistence(timeout: 5))

        // Chat → PlanPickerSheet hides BYOK.
        tap(app, "tab.chat")
        let chatResume = app.descendants(matching: .any)["chatResumeAI"].firstMatch
        XCTAssertTrue(chatResume.waitForExistence(timeout: 8), "Chat free-mode Resume AI button exists")
        chatResume.tap()
        XCTAssertTrue(exists(app, "planPicker.standard"), "Chat opens PlanPickerSheet")
        XCTAssertFalse(
            app.descendants(matching: .any)["planPicker.byok"].firstMatch.exists,
            "Chat PlanPickerSheet must NOT show planPicker.byok"
        )
        tap(app, "planPicker.close")
        XCTAssertTrue(app.descendants(matching: .any)["planPicker.standard"].firstMatch.waitForNonExistence(timeout: 5))
    }
}
