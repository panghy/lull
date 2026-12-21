import XCTest

/// LUL-121: the night card of the back-fill step, in LULL_MOCK with a fixed clock (LULL_NOW, LULL_SCREENSHOT=1 holds it still).
final class NightOnboardingUITests: LullUITestCase {
    /// R121_VARIANT (the shots): 12h (default), 24h (a 24-hour phone) or ax5 (the largest accessibility text size).
    let variant = ProcessInfo.processInfo.environment["R121_VARIANT"] ?? "12h"
    @MainActor func shot(_ label: String) { keepLayoutShot("\(variant) \(label)") }
    var variantArgs: [String] {
        switch variant {
        case "24h": ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        case "ax5": ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        default: []
        }
    }
    @MainActor func night(_ now: String, extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1", "LULL_ONBOARDING": "1", "LULL_TIER": "byok",
                                 "LULL_SCREENSHOT": "1", "LULL_ONBOARDING_STEP": "today"].merging(extra) { $1 }
        app.launchArguments = variantArgs
        app.launch()
        tap(app, "mockSignIn")
        XCTAssertTrue(exists(app, "backfillTitle"))
        return app
    }
    /// Scrolls until the element is on screen (the AX5 shots show the time rows, not the top of the page).
    @MainActor func scrollTo(_ app: XCUIApplication, _ id: String) {
        let el = app.descendants(matching: .any)[id].firstMatch
        for _ in 0..<8 where !(el.exists && el.isHittable) { app.swipeUp(velocity: .slow) }
    }
    @MainActor func has(_ app: XCUIApplication, _ id: String) -> Bool { app.descendants(matching: .any)[id].firstMatch.exists }

    @MainActor func test0315OffersTwoOptionsNothingPickedAndContinueWaits() {
        let app = night("2026-12-09T03:15")
        XCTAssertTrue(exists(app, "nightQuestion"))
        XCTAssertTrue(exists(app, "night.asleep")); XCTAssertTrue(has(app, "night.awake"))
        XCTAssertFalse(has(app, "night.notInBed")); XCTAssertFalse(has(app, "night.upForDay"))
        XCTAssertFalse(has(app, "includeNight"), "Add last night is hidden at night")
        XCTAssertFalse(app.buttons["backfillContinue"].isEnabled, "nothing is picked")
        XCTAssertFalse(app.buttons["night.asleep"].isSelected)
        shot("0315 nothing picked")
    }

    @MainActor func test0430OffersAsleepAwakeAndUpForTheDay() {
        let app = night("2026-12-09T04:30")
        XCTAssertTrue(exists(app, "night.asleep")); XCTAssertTrue(has(app, "night.awake")); XCTAssertTrue(has(app, "night.upForDay"))
        XCTAssertFalse(has(app, "night.notInBed"))
        shot("0430 options")
    }

    @MainActor func test0520OffersOnlyAsleepAndUpForTheDay() {
        let app = night("2026-12-09T05:20")
        XCTAssertTrue(exists(app, "night.asleep")); XCTAssertTrue(has(app, "night.upForDay"))
        XCTAssertFalse(has(app, "night.awake"), "a wake from 5:00 closes the night")
        shot("0520 options")
    }

    @MainActor func test2100OffersNotInBedYetAndNoUpForTheDay() {
        let app = night("2026-12-08T21:00")
        XCTAssertTrue(exists(app, "night.asleep")); XCTAssertTrue(has(app, "night.awake")); XCTAssertTrue(has(app, "night.notInBed"))
        XCTAssertFalse(has(app, "night.upForDay"))
        tap(app, "night.notInBed")
        XCTAssertFalse(has(app, "downAt.readout"), "asks nothing more")
        XCTAssertFalse(has(app, "addLastFeed"), "no feed row")
        XCTAssertTrue(app.buttons["backfillContinue"].isEnabled)
        shot("2100 not in bed")
    }

    @MainActor func test0700IsTodaysFlowUnchanged() {
        let app = night("2026-12-09T07:00")
        XCTAssertTrue(exists(app, "includeNight"))
        XCTAssertFalse(has(app, "night.asleep"))
    }

    @MainActor func testAsleepAsksOnePickerAndANewbornSeesTheFeedRowOpen() {
        let app = night("2026-12-09T03:15", extra: ["LULL_BABY_AGE_DAYS": "14"])
        tap(app, "night.asleep")
        XCTAssertTrue(app.buttons["night.asleep"].isSelected)
        XCTAssertTrue(exists(app, "downAt.readout"))
        XCTAssertFalse(has(app, "wokeAt.readout"))
        XCTAssertTrue(exists(app, "feedingNow"), "open by default for a newborn")
        if variant == "ax5" { scrollTo(app, "downAt.readout") }
        XCTAssertTrue(app.buttons["backfillContinue"].isEnabled)
        shot("asleep newborn")
    }

    @MainActor func testAnOlderBabysFeedRowIsBehindAChip() {
        let app = night("2026-12-09T03:15")
        tap(app, "night.asleep")
        XCTAssertFalse(has(app, "feedingNow"))
        tap(app, "addLastFeed")
        XCTAssertTrue(exists(app, "feedingNow"))
    }

    @MainActor func testAwakeAsksBothPickers() {
        let app = night("2026-12-09T03:15")
        tap(app, "night.awake")
        XCTAssertTrue(exists(app, "downAt.readout")); XCTAssertTrue(exists(app, "wokeAt.readout"))
        if variant == "ax5" { scrollTo(app, "downAt.readout"); shot("awake pickers down"); scrollTo(app, "wokeAt.minus5") }
        shot("awake pickers")
    }

    @MainActor func testNapsAreCollapsedAndSayYesterdaysAfterMidnight() {
        let app = night("2026-12-09T03:15")
        tap(app, "night.asleep")
        let heading = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "yesterday's naps")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 8), "Add yesterday's naps")
        XCTAssertFalse(has(app, "addNap"), "collapsed")
        shot("naps collapsed")
        tap(app, "addNapsDisclosure")
        XCTAssertTrue(exists(app, "addNap"))
        shot("naps open")
    }

    @MainActor func testAsleepGoesOnToThePlanAndHomeShowsTheOpenNight() {
        let app = night("2026-12-09T03:15")
        tap(app, "night.asleep")
        tap(app, "backfillContinue")
        XCTAssertTrue(exists(app, "planReady", timeout: 20) || exists(app, "planContinue", timeout: 20))
        shot("plan ready")
        tap(app, "planContinue")
        tap(app, "notifLater")
        XCTAssertTrue(exists(app, "tab.home", timeout: 15))
        shot("home asleep")
    }

    @MainActor func testUpForTheDayGoesOnToThePlan() {
        let app = night("2026-12-09T04:30")
        tap(app, "night.upForDay")
        XCTAssertTrue(exists(app, "wakeTime.readout"))
        tap(app, "backfillContinue")
        XCTAssertTrue(exists(app, "planReady", timeout: 20) || exists(app, "planContinue", timeout: 20))
    }

    @MainActor func testAwakeGoesOnToThePlan() {
        let app = night("2026-12-09T03:15")
        tap(app, "night.awake")
        tap(app, "backfillContinue")
        XCTAssertTrue(exists(app, "planReady", timeout: 20) || exists(app, "planContinue", timeout: 20))
        // one line each, no "·" (P&D): the subtitle is one text of three lines, read in order
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Night began'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        XCTAssertTrue(line.label.contains("\nMorning ") && line.label.contains("\nNext nap about "), line.label)
        XCTAssertFalse(line.label.contains("·"), line.label)
        shot("plan ready awake")
    }

    @MainActor func testNotInBedOpensTheNapsByItself() {
        let app = night("2026-12-08T21:00")
        tap(app, "night.notInBed")
        XCTAssertTrue(exists(app, "addNap"), "Add today's naps is open")
        shot("2100 not in bed naps open")
    }

    @MainActor func testTheTimeRowKeepsTheLabelAndHintOnOneLineWithTheTimeBelow() {
        let app = night("2026-12-09T03:15")
        tap(app, "night.asleep")
        let hint = app.descendants(matching: .any)["downAt.hint"].firstMatch
        let time = app.descendants(matching: .any)["downAt.readout"].firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 8)); XCTAssertTrue(time.exists)
        XCTAssertTrue(hint.label.hasPrefix("Went down at"), hint.label)
        XCTAssertLessThan(hint.frame.minY, time.frame.minY, "the time is below")
        if variant != "ax5" { XCTAssertLessThan(hint.frame.height, 60, "one line at the default size") }
    }
}
