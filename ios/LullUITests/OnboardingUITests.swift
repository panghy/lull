import XCTest

final class OnboardingUITests: LullUITestCase {
    /// LUL-84: keeps the animations (the today step's exclusivity crash (0f3a7ec) came while its list changed).
    override class var withoutAnimations: Bool { false }

    /// Public onboarding (Standard managed path): Baby → Plan Picker → Questions → Backfill → Plan → Notifications → Home,
    /// with zero OpenRouter or model-picker UI and visible non-medical-advice disclosure.
    @MainActor func testPublicManagedOnboardingSkipsOpenRouterAndModel() {
        let app = launchOnboarding(extra: ["LULL_TIER": "free"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertTrue(exists(app, "nonMedicalDisclosure"))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        XCTAssertTrue(exists(app, "planPicker.standard"))
        XCTAssertTrue(exists(app, "planPicker.pro"))
        tap(app, "planPicker.subscribe")
        XCTAssertFalse(app.buttons["connectOpenRouter"].exists)
        XCTAssertFalse(exists(app, "modelStep", timeout: 1))
        var guardCount = 0
        while !app.descendants(matching: .any)["backfillTitle"].exists && guardCount < 8 {
            let option = app.descendants(matching: .any)["q.option.0"].firstMatch
            if option.waitForExistence(timeout: 4) { option.tap() }
            guardCount += 1
        }
        XCTAssertTrue(exists(app, "backfillTitle"))
        tap(app, "addNap")
        tap(app, "backfillContinue")
        XCTAssertTrue(exists(app, "planReady", timeout: 20))
        tap(app, "planContinue")
        tap(app, "notifAllow")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10))
    }

    /// Free manual-logging path: Baby → Plan Picker → Continue free → Home (with Resume AI pill, no AI steps).
    @MainActor func testPublicFreeOnboardingLandsOnHome() {
        let app = launchOnboarding(extra: ["LULL_TIER": "free"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        XCTAssertTrue(exists(app, "planPicker.free"))
        tap(app, "planPicker.free")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10))
        XCTAssertTrue(exists(app, "homeResumeAI"))
    }

    /// Screenshots of the new public onboarding & Plan Picker flow (LULL_SHOTS_DIR=/path); skipped otherwise.
    @MainActor func testScreenshotsOfOnboardingMonetization() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"], !dir.isEmpty else {
            throw XCTSkip("no LULL_SHOTS_DIR")
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) {
            sleep(1)
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }

        // 1. Managed onboarding flow: Baby → Plan Picker (Annual / bottom / Monthly) → Questions (no OpenRouter/Model)
        let app = launchOnboarding(extra: ["LULL_TIER": "free"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        app.swipeUp()
        shot(app, "1-onboarding-baby")
        tap(app, "babyContinue")
        XCTAssertTrue(exists(app, "planPicker.standard"))
        shot(app, "2-plan-picker-annual")
        app.swipeUp()
        shot(app, "3-plan-picker-bottom")
        app.swipeDown()
        let monthly = app.segmentedControls["planPicker.cadence"].buttons["Monthly"]
        if monthly.waitForExistence(timeout: 4) { monthly.tap() }
        shot(app, "4-plan-picker-monthly")
        tap(app, "planPicker.subscribe")
        _ = app.descendants(matching: .any)["q.option.0"].firstMatch.waitForExistence(timeout: 8)
        shot(app, "5-onboarding-managed-questions")
        app.terminate()

        // 2. Free manual-logging flow: Plan Picker → Continue free → Home
        let freeApp = launchOnboarding(extra: ["LULL_TIER": "free"])
        tap(freeApp, "mockSignIn")
        let freeName = freeApp.textFields["babyName"]
        XCTAssertTrue(freeName.waitForExistence(timeout: 8))
        freeName.tap(); freeName.typeText("Mika")
        tap(freeApp, "pronoun.she")
        tap(freeApp, "birthDateChoose")
        tap(freeApp, "feeding.breast")
        tap(freeApp, "babyContinue")
        XCTAssertTrue(exists(freeApp, "planPicker.free"))
        tap(freeApp, "planPicker.free")
        XCTAssertTrue(freeApp.staticTexts["stateTitle"].waitForExistence(timeout: 10))
        freeApp.swipeUp()
        shot(freeApp, "6-free-mode-home")
    }

    /// Sign in, baby, key, model, model questions, back-fill, first plan, notifications, then Home with a plan.
    @MainActor func testOnboardingFromSignInToHomeWithAPlan() {
        let app = launchOnboarding()
        // The Sign in with Apple sheet cannot be driven by XCUITest: the mock build shows a stand-in button.
        tap(app, "mockSignIn")
        // Baby
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        // Key
        // "Connect with OpenRouter" (the mock build answers the sign-in sheet by itself)
        XCTAssertTrue(app.buttons["connectOpenRouter"].waitForExistence(timeout: 8))
        tap(app, "connectOpenRouter")
        // Model and reasoning (medium is the default)
        XCTAssertTrue(exists(app, "modelStep"))
        tap(app, "modelContinue")
        // Model questions: tap the first option of each one until the back-fill shows
        var guardCount = 0
        while !app.descendants(matching: .any)["backfillTitle"].exists && guardCount < 8 {
            let option = app.descendants(matching: .any)["q.option.0"].firstMatch
            if option.waitForExistence(timeout: 4) { option.tap() }
            guardCount += 1
        }
        // Today's back-fill: one nap, then on
        XCTAssertTrue(exists(app, "backfillTitle"))
        tap(app, "addNap")
        tap(app, "backfillContinue")
        // First plan
        XCTAssertTrue(exists(app, "planReady", timeout: 20))
        tap(app, "planContinue")
        // Notifications, with a reason
        XCTAssertTrue(exists(app, "notifReason"))
        tap(app, "notifAllow")
        // Home, with a plan
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10))
        XCTAssertTrue(exists(app, "headline"), "a line about the plan's next nap and bedtime is on Home")
        XCTAssertFalse(app.descendants(matching: .any)["headline"].firstMatch.label.isEmpty)
    }

    /// Forward to the today step, back to the model step, and forward again: no error, and the answers are not sent
    /// a second time (which would fail).
    @MainActor func testBackAndForwardOverTheQuestionsHasNoError() {
        let app = launchOnboarding()
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        let key = app.secureTextFields["keyField"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        key.tap(); key.typeText("sk-or-v1-abcdef123456")
        tap(app, "keyCheck")
        XCTAssertTrue(exists(app, "modelStep"))
        tap(app, "modelContinue")
        func answerAll() {
            var n = 0
            while !app.descendants(matching: .any)["backfillTitle"].exists && n < 8 {
                let option = app.descendants(matching: .any)["q.option.0"].firstMatch
                if option.waitForExistence(timeout: 4) { option.tap() }
                n += 1
            }
        }
        answerAll()
        XCTAssertTrue(exists(app, "backfillTitle"))
        // The answers were sent: Back from today goes to the model step (nothing to ask again), and forward comes back to today
        tap(app, "onboardingBack")
        XCTAssertTrue(exists(app, "modelStep"))
        tap(app, "modelContinue")
        XCTAssertTrue(exists(app, "backfillTitle"))
        XCTAssertFalse(app.descendants(matching: .any)["questionsRetry"].exists, "no failed send")
        XCTAssertFalse(app.staticTexts["Your answers were not sent. Check your connection and try again."].exists)
    }

    /// The controls of the today step respond: toggles switch, a picked time sticks the first time, and the one-line box
    /// goes once a time is entered.
    /// LUL-84: it starts on the today step (LULL_ONBOARDING_STEP=today); the walk there, the same taps and checks, stays in
    /// testBackAndForwardOverTheQuestionsHasNoError.
    @MainActor func testTodayStepControlsRespond() {
        let app = launchOnboarding(extra: ["LULL_ONBOARDING_STEP": "today"])
        tap(app, "mockSignIn")
        XCTAssertTrue(exists(app, "backfillTitle"))
        XCTAssertTrue(exists(app, "backfillText"), "the one-line box is there before any time is entered")
        // toggles switch
        let night = app.switches["includeNight"]
        XCTAssertTrue(night.waitForExistence(timeout: 5))
        let before = night.value as? String
        night.tap()
        XCTAssertNotEqual(night.value as? String, before, "the toggle switched")
        night.tap()
        XCTAssertEqual(night.value as? String, before)
        // a nap: add it, switch Still asleep, remove it
        tap(app, "addNap")
        XCTAssertFalse(app.descendants(matching: .any)["backfillText"].exists, "a time was entered: the box is gone")
        let still = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'stillAsleep.'")).firstMatch
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        let stillBefore = still.value as? String
        still.tap()
        XCTAssertNotEqual(still.value as? String, stillBefore)
        app.buttons["Remove nap"].firstMatch.tap()
        XCTAssertTrue(exists(app, "backfillText"), "no time left: the box is back")
        // the time selector: a nudge sticks the first time, and the one-line box goes
        XCTAssertTrue(exists(app, "bedtime.readout"))
        let hint = app.staticTexts["bedtime.hint"]
        let hintBefore = hint.label   // compared with itself only: the id's text may carry the label too (timeBelow layout), so no bare-hint assertion
        tap(app, "bedtime.minus5")
        XCTAssertNotEqual(hint.label, hintBefore, "the first nudge was kept")
        XCTAssertTrue(app.descendants(matching: .any)["backfillText"].waitForNonExistence(timeout: 2), "a time was entered: the box is gone")
        XCTAssertFalse(app.descendants(matching: .any)["backfillText"].waitForExistence(timeout: 1), "and it does not come back")
    }

    @MainActor func testBabyStepNeedsAPronounAndReturnClosesTheKeyboard() {
        let app = launchOnboarding()
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika\n")   // Return closes the keyboard
        XCTAssertEqual(app.keyboards.count, 0, "the keyboard is gone")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")
        XCTAssertFalse(app.secureTextFields["keyField"].waitForExistence(timeout: 2), "no pronoun: Continue says so and stays")
        tap(app, "pronoun.they")
        tap(app, "babyContinue")
        XCTAssertTrue(app.secureTextFields["keyField"].waitForExistence(timeout: 8))
    }

    /// The keyboard goes with a tap on the page too, and the chips still work after that.
    @MainActor func testATapOutsideTheNameFieldClosesTheKeyboardWithoutBlockingChips() {
        let app = launchOnboarding()
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard came up")
        app.staticTexts["Tell me about them"].tap()   // a tap outside the field
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap outside closes it")
        tap(app, "pronoun.she")                        // not blocked
        XCTAssertEqual(app.descendants(matching: .any)["pronoun.she"].firstMatch.isSelected, true)
        name.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard came back")
        name.tap()                                     // a tap inside the focused field moves the cursor
        XCTAssertTrue(app.keyboards.firstMatch.exists, "a tap inside the field leaves the keyboard up")
        Thread.sleep(forTimeInterval: 1)
        // a scroll closes it too: dragged from above the keyboard (on a short phone it covers the middle of the screen, and the tap in the field leaves an edit menu higher up)
        let top = app.windows.firstMatch
        top.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(forDuration: 0.05, thenDragTo: top.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a scroll closes it")
        tap(app, "birthDateChoose")                    // the picker still takes its tap
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5))
        name.tap(); XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        tap(app, "hasDueDate")                         // and the toggle takes its own
        XCTAssertTrue(app.descendants(matching: .any)["dueDate"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testOnboardingWithNoPlannerYetStillReachesHome() {
        let app = launchOnboarding(extra: ["LULL_MISSING_ROUTES": "settings,onboarding,plan,chat"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.formula")
        tap(app, "babyContinue")
        let key = app.secureTextFields["keyField"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        key.tap(); key.typeText("sk-or-v1-abcdef123456")
        tap(app, "keyCheck")
        tap(app, "keySkip") // the server cannot take a key yet
        XCTAssertTrue(exists(app, "backfillTitle"))
        tap(app, "backfillContinue")
        XCTAssertTrue(exists(app, "planNotReady", timeout: 20))
        tap(app, "planContinue")
        tap(app, "notifLater")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake")
    }

    // MARK: LUL-192 Onboarding paywall polish + hide BYOK

    @MainActor func testOnboardingPaywallPolishCopyBillingLineAndNoBYOK() {
        let app = launch(now: "2027-01-01T14:10", extra: ["LULL_ONBOARDING": "1", "LULL_TIER": "free"])
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")

        XCTAssertTrue(exists(app, "planPicker.standard"))
        XCTAssertTrue(exists(app, "planPicker.pro"))
        XCTAssertFalse(
            app.descendants(matching: .any)["planPicker.byok"].firstMatch.exists,
            "Onboarding paywall must not show planPicker.byok"
        )

        let proCard = app.descendants(matching: .any)["planPicker.pro"].firstMatch
        XCTAssertTrue(proCard.label.contains("Cancel anytime"), "Pro card subline must say Cancel anytime: \(proCard.label)")
        XCTAssertFalse(proCard.label.contains("Upgrade anytime"), "Pro card must not say Upgrade anytime: \(proCard.label)")

        let subscribe = app.buttons["planPicker.subscribe"].firstMatch
        XCTAssertTrue(subscribe.waitForExistence(timeout: 5))
        XCTAssertEqual(subscribe.label, "Try Standard free for 7 days")

        let billingLine = app.staticTexts["planPicker.billingLine"].firstMatch
        XCTAssertTrue(billingLine.waitForExistence(timeout: 5), "Eligible Standard shows billing line under CTA")
        XCTAssertTrue(
            billingLine.label.contains("Free for 7 days, then $119.99/year. Cancel anytime in Settings before "),
            "Annual billing line copy: \(billingLine.label)"
        )
        XCTAssertTrue(billingLine.label.contains("and you won't be charged."), "Annual billing line ending: \(billingLine.label)")

        // Switching to Monthly keeps the trial CTA and updates the billing line to /month.
        let monthly = app.segmentedControls["planPicker.cadence"].buttons["Monthly"]
        XCTAssertTrue(monthly.waitForExistence(timeout: 5))
        monthly.tap()
        XCTAssertEqual(subscribe.label, "Try Standard free for 7 days")
        XCTAssertTrue(
            app.waitUntil(timeout: 4) {
                billingLine.exists && billingLine.label.contains("Free for 7 days, then $12.99/month.")
            },
            "Monthly billing line copy: \(billingLine.label)"
        )

        // Selecting Pro updates CTA to "Subscribe to Pro" and hides the billing line.
        proCard.tap()
        XCTAssertTrue(
            app.waitUntil(timeout: 4) { subscribe.label == "Subscribe to Pro" },
            "Pro CTA: \(subscribe.label)"
        )
        XCTAssertTrue(billingLine.waitForNonExistence(timeout: 3), "Billing line hides when Pro is selected")
    }

    @MainActor func testOnboardingPaywallIneligibleHidesTrialAndBillingLine() {
        let app = launch(
            now: "2027-01-01T14:10",
            extra: ["LULL_ONBOARDING": "1", "LULL_TIER": "free", "LULL_PAYWALL_INELIGIBLE": "1"]
        )
        tap(app, "mockSignIn")
        let name = app.textFields["babyName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap(); name.typeText("Mika")
        tap(app, "pronoun.she")
        tap(app, "birthDateChoose")
        tap(app, "feeding.breast")
        tap(app, "babyContinue")

        XCTAssertTrue(exists(app, "planPicker.standard"))
        XCTAssertFalse(
            app.descendants(matching: .any)["planPicker.byok"].firstMatch.exists,
            "Onboarding paywall must not show planPicker.byok when ineligible"
        )
        let subscribe = app.buttons["planPicker.subscribe"].firstMatch
        XCTAssertTrue(subscribe.waitForExistence(timeout: 5))
        XCTAssertEqual(subscribe.label, "Subscribe to Standard")
        XCTAssertFalse(
            app.staticTexts["planPicker.billingLine"].firstMatch.exists,
            "Billing line must be hidden when user is not trial-eligible"
        )
        let stdCard = app.descendants(matching: .any)["planPicker.standard"].firstMatch
        XCTAssertTrue(stdCard.label.contains("Cancel anytime"), "Ineligible Standard card subline: \(stdCard.label)")
    }

    // MARK: Planner fields
}
