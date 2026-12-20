import XCTest

final class SettingsKeyUITests: LullUITestCase {
    @MainActor func testDecisionBannerAndSettings() {
        let app = launch(extra: ["LULL_DECISION": "1"])
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 8))
        // the big buttons are hidden while it asks (a sleep change answering it: DecisionSheetsTests); an answer closes it, and they are back
        XCTAssertFalse(app.buttons["btn.asleep"].exists)
        tap(app, "decision.let_sleep")
        XCTAssertTrue(app.descendants(matching: .any)["decisionBanner"].waitForNonExistence(timeout: 2))
        XCTAssertFalse(app.descendants(matching: .any)["decisionBanner"].waitForExistence(timeout: 1), "and it does not come back")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
        // a non-redundant answer stays in History as a read-only detail with one action
        tap(app, "tab.history")
        let row = app.buttons["logRow.decision"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(row.label.contains("let_sleep") || row.label.contains("promptId"), row.label)
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["decisionDetail"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.datePickers.firstMatch.exists, "no time to change")
        XCTAssertFalse(app.buttons["saveEvent"].exists)
        // LUL-55: [ × ] [ 🗑 ] at the top left, no bar at the bottom: within reach without scrolling
        let trash = app.buttons["deleteEvent"], close = app.buttons["closeDecision"]
        XCTAssertEqual(close.label, "Close", "the × reads Close (there is nothing to save)")
        XCTAssertTrue(trash.waitForExistence(timeout: 5)); XCTAssertTrue(trash.isHittable, "the trash is in the bar, no scrolling")
        XCTAssertLessThan(close.frame.maxX, trash.frame.minX + 1, "× far left, the trash beside it")
        XCTAssertLessThan(trash.frame.maxY, app.windows.firstMatch.frame.midY, "at the top")
        tap(app, "deleteEvent")
        XCTAssertTrue(app.buttons["confirmDelete"].firstMatch.waitForExistence(timeout: 5), "asks first")
        tap(app, "confirmDelete")
        XCTAssertTrue(app.buttons["logRow.decision"].waitForNonExistence(timeout: 5), "deleted")
        XCTAssertFalse(app.buttons["logRow.decision"].waitForExistence(timeout: 1), "and it does not come back")
        tap(app, "tab.settings")
        settingsRow(app, "keyRow")
        // slow swipes until the cost shows: one fast swipe flings a small screen (the SE) past it
        let cost = app.staticTexts["todayCost"], amount = app.staticTexts["$0.083"]
        for _ in 0..<6 where !(cost.exists || amount.exists) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(cost.waitForExistence(timeout: 5) || amount.waitForExistence(timeout: 5))
    }

    // MARK: The model picker

    @MainActor func testTheModelPickerSearchesChoosesAndSaves() {
        let app = launch()
        tap(app, "tab.settings")
        settingsRow(app, "modelPicker").tap()   // below Babies, Stats and Subscription since #197: scroll to it
        XCTAssertTrue(app.buttons["model.anthropic/claude-sonnet-5.5"].waitForExistence(timeout: 8), "Recommended on top")
        XCTAssertTrue(app.staticTexts["Recommended"].exists && app.staticTexts["All models"].exists)
        let search = app.searchFields.firstMatch
        search.tap(); search.typeText("llama")
        XCTAssertTrue(app.buttons["model.meta-llama/llama-4-70b"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["model.anthropic/claude-sonnet-5.5"].exists, "filtered as you type")
        XCTAssertTrue(app.staticTexts["Meta · $0.60 / $0.60 per 1M"].exists, "name, provider and a rough cost")
        app.buttons["model.meta-llama/llama-4-70b"].tap()
        XCTAssertTrue(app.buttons["modelPicker"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Llama 4 70B"].exists || app.buttons["modelPicker"].label.contains("meta-llama/llama-4-70b") || app.buttons["modelPicker"].label.contains("Llama"), "the row shows the choice")
    }

    @MainActor func testAFailedModelSaveKeepsTheListOpenAndSaysSoThenASecondTapSaves() {
        let app = launch(extra: ["LULL_FAIL_MODEL_SAVE": "1"])
        tap(app, "tab.settings")
        settingsRow(app, "modelPicker").tap()   // below Babies, Stats and Subscription since #197: scroll to it
        let llama = app.buttons["model.meta-llama/llama-4-70b"]
        XCTAssertTrue(llama.waitForExistence(timeout: 8))
        llama.tap()
        XCTAssertTrue(app.staticTexts["Could not save that. Try again."].waitForExistence(timeout: 5), "the failure is shown, pinned above the list")
        XCTAssertTrue(llama.exists, "the list stays open")
        llama.tap()   // the second try works
        XCTAssertTrue(app.buttons["modelPicker"].waitForExistence(timeout: 5))
        XCTAssertTrue(llama.waitForNonExistence(timeout: 2), "the list closed after a good save")
        XCTAssertTrue(app.buttons["modelPicker"].label.contains("Llama 4 70B"), "the row shows the name")
    }

    @MainActor func testOfflineThePickerShowsOnlyTheRecommendedModels() {
        let app = launch(extra: ["LULL_MISSING_ROUTES": "models"])
        tap(app, "tab.settings")
        settingsRow(app, "modelPicker").tap()   // below Babies, Stats and Subscription since #197: scroll to it
        XCTAssertTrue(app.buttons["model.google/gemini-3-flash"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["All models"].exists, "no full list without the route")
    }

    // MARK: Settings is never a dead end

    @MainActor func testSettingsHasOneKeyCardLikeOnboarding() {
        let app = launch()
        tap(app, "tab.settings")
        settingsRow(app, "keyRow")
        XCTAssertFalse(app.buttons["Save key"].exists, "the old Save key button is gone")
        XCTAssertFalse(app.secureTextFields["Or paste a new key"].exists, "and the old paste field")
        tap(app, "keyRow")     // the one row for the key leads to Change key
        tap(app, "keyCardOpen")
        XCTAssertTrue(app.buttons["connectOpenRouter"].waitForExistence(timeout: 5), "Connect with OpenRouter first")
        let field = app.secureTextFields["keyField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "a pasted key second")
        field.tap(); field.typeText("nope")
        tap(app, "keyCheck")
        XCTAssertTrue(app.staticTexts["OpenRouter did not accept that key. Check it and paste it again."].waitForExistence(timeout: 5)
                      || app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'did not accept'")).firstMatch.waitForExistence(timeout: 5), "the same error as onboarding")
        field.tap(); field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "sk-or-v1-abcd7777")
        tap(app, "keyCheck")
        XCTAssertTrue(app.buttons["keyCardOpen"].waitForExistence(timeout: 8), "the card closes once the key is saved")
        XCTAssertTrue(app.staticTexts["Connected, ends 7777"].waitForExistence(timeout: 5) || app.descendants(matching: .any)["keyMasked"].firstMatch.label.contains("7777"))
    }

    // MARK: Onboarding

    /// Settings → Debug: each call says when it ran (today's time, Yesterday, then the date), which kind of timeout timed out, and its
    /// cached tokens.
    @MainActor func testDebugCallsShowTheirTimeAndTheTimeoutKind() {
        // the flat list (an older server without turns); testDebugGroupsAPlanTurnWithItsCorrection checks the same on turns
        let app = launch(now: "2026-12-08T14:10", extra: ["LULL_DEBUG_TURNS": "off"])
        tap(app, "tab.settings")
        // the key is one row that leads to Change key and Debug; neither is on the main list (from
        // testTheKeyIsOneRowThatLeadsToChangeKeyAndDebug, LUL-62 P9)
        let row = settingsRow(app, "keyRow")
        XCTAssertFalse(app.buttons["keyCardOpen"].exists, "Change key is behind the row")
        XCTAssertFalse(app.descendants(matching: .any)["debugLink"].exists, "and so is Debug")
        XCTAssertTrue(row.label.contains("OpenRouter key") && row.label.contains("Connected"), "the row reads OpenRouter key and its status: \(row.label)")
        row.tap()
        XCTAssertTrue(app.buttons["keyCardOpen"].waitForExistence(timeout: 5))
        tap(app, "debugLink")
        let whens = app.staticTexts.matching(identifier: "debugCall.when")
        XCTAssertTrue(whens.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(whens.firstMatch.label.hasPrefix("2:10"), whens.firstMatch.label)
        XCTAssertTrue(app.staticTexts["timeout · idle"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Yesterday 12:10'")).firstMatch.exists)
        // the newest call's numbers, with the tokens read from the prompt cache
        let tokens = app.staticTexts.matching(identifier: "debugCall.tokens").firstMatch
        XCTAssertTrue(tokens.label.hasPrefix("2,400 tok · 1,800 cached · $0.0040"), tokens.label)
    }

    /// LUL-68: Settings → Debug shows one row per planner turn. A turn that needed a correction reads "Plan · 2 model calls (…)" and
    /// opens in place on its two calls; single-call turns read like the calls did.
    @MainActor func testDebugGroupsAPlanTurnWithItsCorrection() {
        let app = launch(now: "2026-12-08T14:10")
        tap(app, "tab.settings"); settingsRow(app, "keyRow").tap(); tap(app, "debugLink")
        // a button for VoiceOver, saying whether it is open
        let plan = app.buttons["Plan · 2 model calls (correction: feed inside nap)"]
        XCTAssertTrue(plan.waitForExistence(timeout: 5), "the corrected plan is one row, a button")
        XCTAssertEqual(plan.identifier, "debugTurn.label")
        XCTAssertEqual(plan.value as? String, "Collapsed")
        XCTAssertTrue(app.staticTexts.matching(identifier: "debugTurn.tokens").firstMatch.exists, "with its summed numbers")
        XCTAssertFalse(app.staticTexts.matching(identifier: "debugTurn.step").firstMatch.exists, "closed until tapped")
        // as on the flat list: the newest turn's time and numbers, the timeout's kind, and yesterday's turn
        let whens = app.staticTexts.matching(identifier: "debugCall.when")
        XCTAssertTrue(whens.firstMatch.label.hasPrefix("2:10"), whens.firstMatch.label)
        XCTAssertTrue(app.staticTexts["timeout · idle"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Yesterday 12:10'")).firstMatch.exists)
        let tokens = app.staticTexts.matching(identifier: "debugCall.tokens").firstMatch
        XCTAssertTrue(tokens.label.hasPrefix("2,400 tok · 1,800 cached · $0.0040"), tokens.label)
        plan.tap()
        let steps = app.staticTexts.matching(identifier: "debugTurn.step")
        XCTAssertTrue(steps.firstMatch.waitForExistence(timeout: 5), "tapping opens the turn in place")
        XCTAssertEqual(plan.value as? String, "Expanded")
        XCTAssertEqual(steps.count, 2)
        XCTAssertTrue(app.staticTexts["Step 1"].exists)
        XCTAssertTrue(app.staticTexts["Step 2 · correction"].exists)
        plan.tap()
        let deadline = Date().addingTimeInterval(5)
        while steps.firstMatch.exists && Date() < deadline { usleep(200_000) }
        XCTAssertFalse(steps.firstMatch.exists, "and tapping again closes it")
        XCTAssertEqual(plan.value as? String, "Collapsed")
    }

    /// LUL-68: a server without `?group=turn` (404) still gets the flat list of calls.
    @MainActor func testDebugFallsBackToTheFlatListOnAnOlderServer() {
        let app = launch(now: "2026-12-08T14:10", extra: ["LULL_DEBUG_TURNS": "off"])
        tap(app, "tab.settings"); settingsRow(app, "keyRow").tap(); tap(app, "debugLink")
        XCTAssertTrue(app.staticTexts.matching(identifier: "debugCall.when").firstMatch.waitForExistence(timeout: 5), "the flat rows show")
        XCTAssertGreaterThanOrEqual(app.staticTexts.matching(identifier: "debugCall.tokens").count, 3, "one row per call")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "debugTurn.label").firstMatch.exists, "no turns")
        XCTAssertFalse(app.descendants(matching: .any)["Plan · 2 model calls (correction: feed inside nap)"].exists)
    }

    // MARK: Home: pinned header, ring higher, swipe to today's feed
}
