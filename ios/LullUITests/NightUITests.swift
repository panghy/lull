import XCTest

final class NightUITests: LullUITestCase {
    /// A stir is a moment: Home stays asleep, the status card says "Stirred at 1:26 AM" with Back asleep, which logs the settle.
    @MainActor func testAfterAStirBackAsleepLogsTheSettle() {
        let started = Date()
        let app = launch(now: "2026-12-08T01:26", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        // LUL-97 (LUL-92 pattern): LULL_NOW starts the app's clock at 1:26 AM, and it keeps running (base + uptime). Under load the
        // launch's wait for idle can cross 60 s so the stir or settle lands in the next minute ("1:27 AM"). So "now" is any minute
        // from 1:26 to 1:26 plus the whole minutes this test has run (the app started after `started`). This still catches any time
        // that is not "now". (LULL_SCREENSHOT=1 would stop the clock, but it also stills the ambient motion and the horizon wave.)
        func minutesNow() -> [String] {
            let ran = max(0, Int(Date().timeIntervalSince(started) / 60))
            return (0...min(ran, 33)).map { "1:\(26 + $0) AM" }
        }
        tap(app, "btn.stirring")
        tap(app, "stir.log")
        let line = app.staticTexts["nightLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 8))
        let stirNow = minutesNow()
        XCTAssertTrue(stirNow.map { "Stirred at \($0)" }.contains(line.label),
                      "at the time it is now (\(stirNow.joined(separator: " – "))): \(line.label)")
        XCTAssertTrue(app.buttons["btn.stirring"].exists && app.buttons["btn.awake"].exists, "still asleep: Stirring and the wake button")
        tap(app, "backAsleep")
        XCTAssertTrue(app.otherElements["card.settled"].waitForExistence(timeout: 5))
        let settleNow = minutesNow()
        XCTAssertTrue(settleNow.map { "Back asleep · \($0)" }.contains(app.buttons["settled.log"].label),
                      "at the time it is now (\(settleNow.joined(separator: " – "))): \(app.buttons["settled.log"].label)")
        tap(app, "settled.log")
        XCTAssertTrue(app.staticTexts["nightLine"].waitForNonExistence(timeout: 3), "back asleep: the line goes")
        XCTAssertFalse(app.staticTexts["nightLine"].waitForExistence(timeout: 1), "and it does not come back")
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.settled"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["logRow.settled"].label.contains("Back asleep"), app.buttons["logRow.settled"].label)
    }

    /// A stir has its badge on the ring: its card says when and what, with Back asleep, after which the badge reads as settled.
    @MainActor func testAStirsBadgeOpensItsCardAndBackAsleepSettlesIt() {
        let app = launch(now: "2026-12-08T01:26", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        tap(app, "btn.stirring")
        tap(app, "stirDetail.fussing")
        tap(app, "stir.log")
        let badge = app.descendants(matching: .any)["ring.stir"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 8))
        XCTAssertEqual(badge.label, "Stirred, 1:26 AM, fussing")
        badge.tap()
        // the ring cards' one look: a bottom card with Back asleep as its one main action, Edit as a quiet link
        let card = app.descendants(matching: .any)["card.stirRecord"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["stirCard.edit"].exists)
        XCTAssertTrue(app.staticTexts["stirCard.subtitle"].label.hasPrefix("1:26 AM · 0 min ago · 5 h 41 into the sleep"), app.staticTexts["stirCard.subtitle"].label)
        XCTAssertTrue(app.staticTexts["Fussing"].exists)
        tap(app, "stirCard.backAsleep")
        XCTAssertTrue(app.otherElements["card.settled"].waitForExistence(timeout: 5))
        tap(app, "settled.log")
        let settled = app.descendants(matching: .any)["ring.stir"].firstMatch
        let deadline = Date().addingTimeInterval(6)
        while !settled.label.contains("back asleep") && Date() < deadline { usleep(300_000) }
        XCTAssertEqual(settled.label, "Stirred at 1:26 AM, back asleep at 1:26 AM")
    }

    /// At 2:10 AM the wake button is Night waking: it ends the sleep, not the night.
    @MainActor func testNightWakingEndsTheSleepNotTheNight() {
        let app = launch(now: "2026-12-08T02:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        let wake = app.buttons["btn.awake"]
        XCTAssertTrue(wake.waitForExistence(timeout: 8))
        XCTAssertEqual(wake.label, "Night waking")
        wake.tap()
        XCTAssertTrue(app.staticTexts["card.eyebrow"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("NIGHT WAKING · "), app.staticTexts["card.eyebrow"].label)
        tap(app, "confirm.awake")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5), "awake: Asleep and Feeding")
        XCTAssertFalse(app.buttons["upForTheDay"].exists, "too early in the night for Up for the day")
        tap(app, "tab.history")
        XCTAssertFalse(app.buttons["logRow.day_start"].waitForExistence(timeout: 2), "the night goes on")
    }

    /// Awake late in the night: "Awake since …. Up for good?" with Up for the day, which ends the night.
    @MainActor func testUpForTheDayFromTheStatusLineEndsTheNight() {
        // the night ended at 12:10 AM: awake since. The Dream feed switch is off: at 4:10 the 3:30 dream feed would be overdue, and its card
        // (#242: shown through the overdue window, to 6:00) asks in place of the night line and the buttons
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_DREAM_FEED": "off"])
        let line = app.staticTexts["nightLine"]
        XCTAssertTrue(line.waitForExistence(timeout: 8))
        XCTAssertTrue(line.label.hasSuffix("Up for good?"), line.label)
        tap(app, "upForTheDay")
        XCTAssertTrue(app.otherElements["card.dayStart"].waitForExistence(timeout: 5))
        tap(app, "dayStart.log")
        XCTAssertTrue(app.staticTexts["nightLine"].waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["nightLine"].waitForExistence(timeout: 1), "and it does not come back")
        tap(app, "tab.history")
        let row = app.buttons["logRow.day_start"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Up for the day"), row.label)
    }

    /// Asleep late in the night, the wake button is Up for the day: it ends the sleep and the night.
    @MainActor func testAsleepLateInTheNightTheButtonIsUpForTheDay() {
        // the Dream feed switch is off: at 4:10 the 3:30 dream feed would be overdue, and its card (#242: shown through the overdue window,
        // to 6:00) asks in place of the buttons
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1", "LULL_DREAM_FEED": "off"])
        let wake = app.buttons["btn.awake"]
        XCTAssertTrue(wake.waitForExistence(timeout: 8))
        XCTAssertEqual(wake.label, "Up for the day")
        wake.tap()
        XCTAssertTrue(app.staticTexts["card.eyebrow"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("UP FOR THE DAY · "))
        tap(app, "confirm.awake")
        tap(app, "tab.history")
        XCTAssertTrue(app.buttons["logRow.day_start"].waitForExistence(timeout: 5))
    }

    /// #242 on screen: at 4:10 with the Dream feed switch on, the 3:30 dream feed is overdue, and its card (shown through the overdue
    /// window, to 6:00) asks Feeding or Skip in place of the night line ("Awake since …. Up for good?") and its button. The two tests above
    /// switch it off to reach the night line; this pins what a parent with the switch on sees instead.
    @MainActor func testAt410WithTheDreamFeedOnItsOverdueCardReplacesTheNightLineAndButtons() {
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open"])
        let banner = app.descendants(matching: .any)["decisionBanner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 8), "the overdue dream feed's card")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'dream feed'")).firstMatch.exists, "it is the dream feed's")
        XCTAssertTrue(app.buttons["decision.feeding"].exists, "Feeding")
        XCTAssertTrue(app.buttons["decision.skip"].exists, "Skip")
        XCTAssertFalse(app.staticTexts["nightLine"].exists, "no night line under it")
        XCTAssertFalse(app.descendants(matching: .any)["upForTheDay"].firstMatch.exists, "nor its Up for the day")
    }

    /// The same at 4:10 while asleep: the dream feed's card asks in place of the buttons (Up for the day among them).
    @MainActor func testAt410AsleepWithTheDreamFeedOnItsOverdueCardReplacesTheButtons() {
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        let banner = app.descendants(matching: .any)["decisionBanner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 8), "the overdue dream feed's card")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'dream feed'")).firstMatch.exists, "it is the dream feed's")
        XCTAssertTrue(app.buttons["decision.feeding"].exists && app.buttons["decision.skip"].exists, "Feeding and Skip")
        XCTAssertFalse(app.buttons["btn.awake"].exists, "no Up for the day button under it")
    }

    // MARK: Notes and "Logged by"

    /// At 2:50 AM, asleep since 7:45 PM: the plan's dream feed (about 120 ml around 3:30) is a ghost with a moon on the night ring. Its card
    /// says Dream feed, the time and the amount; Log it opens the Feeding card prefilled; saved, the ghost goes. Coming up lists it.
    @MainActor func testTheDreamFeedIsAGhostOnTheNightRingWithItsCardAndComingUpRow() {
        // LUL-137: predicted bottle/dream-feed volumes require >= 3 live bottles in the last 7 days
        let app = launch(now: "2026-12-08T02:50", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1", "LULL_BOTTLE_HISTORY": "3"])
        let ghost = app.descendants(matching: .any).matching(identifier: "ring.predicted").firstMatch
        XCTAssertTrue(ghost.waitForExistence(timeout: 8), "the dream feed's ghost")
        XCTAssertEqual(ghost.label, "Predicted dream feed, about 120 millilitres, most likely 3:30 AM")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Dream feed in", "one countdown, not a second Feed in")
        ghost.tap()
        let title = app.descendants(matching: .any)["predictedFeed.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Dream feed, in about 40 min")
        XCTAssertEqual(app.staticTexts["predictedFeed.summary"].label, "~3:30 AM for ~120 ml")
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.why"].firstMatch.exists)
        let log = app.buttons["predictedFeed.log"]
        XCTAssertEqual(log.label, "Log this dream feed")
        log.tap()
        XCTAssertTrue(app.descendants(matching: .any)["card.feed"].firstMatch.waitForExistence(timeout: 5), "the Feeding card")
        XCTAssertTrue(app.segmentedControls["feedKind"].buttons["Bottle"].isSelected, "on Bottle")
        XCTAssertEqual(app.staticTexts["ml.value"].label, "120 ml")
        tap(app, "bottle.save")
        XCTAssertTrue(app.descendants(matching: .any)["card.feed"].firstMatch.waitForNonExistence(timeout: 2))
        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        let deadline = Date().addingTimeInterval(5)
        while ghosts.count != 0 && Date() < deadline { usleep(300_000) }
        XCTAssertEqual(ghosts.count, 0, "fed: the dream feed's ghost goes")
        XCTAssertNotEqual(app.staticTexts["stateTitle"].label, "Dream feed in", "and its countdown")
    }

    @MainActor func testComingUpListsTheDreamFeed() {
        // LUL-137: predicted bottle/dream-feed volumes require >= 3 live bottles in the last 7 days
        let app = launch(now: "2026-12-08T02:50", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1", "LULL_BOTTLE_HISTORY": "3"])
        XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 8))
        app.swipeLeft()
        let row = app.descendants(matching: .any)["timeline.predicted-p-df"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the dream feed is coming up")
        XCTAssertEqual(row.label, "Dream feed, around 3:30 AM, about 120 ml")
    }

    /// The Dream feed switch was turned off after the plan was made: its stale dream feed row shows nowhere (no ghost, no countdown, no
    /// Coming up row), without waiting for a re-plan.
    @MainActor func testWithTheDreamFeedSwitchOffTheStaleRowShowsNowhere() {
        let app = launch(now: "2026-12-08T02:50", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1", "LULL_DREAM_FEED": "off"])
        XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["stateTitle"].label.hasPrefix("Dream feed"), app.staticTexts["stateTitle"].label)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "ring.predicted").count, 0, "no ghost")
        app.swipeLeft()
        XCTAssertFalse(app.descendants(matching: .any)["timeline.predicted-p-df"].firstMatch.waitForExistence(timeout: 3), "no Coming up row")
    }

    @MainActor func testAsleepHomeShowsTheCentreTheChipAndTheZoneBar() {
        // asleep at 4:30, the wake at 5:20 is within the hour: the bar shows
        let app = launch(now: "2026-12-08T16:30")
        // past the nap's ideal put-down time (3:35): Home's own put-down card asks in place of the buttons; Putting down opens the Asleep card
        tap(app, "decision.putting_down"); tap(app, "confirm.asleep")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Wake in", "50 minutes to the wake: a countdown")
        // LUL-70: the pill is the asleep time, read after the countdown (the must-wake is in the zone bar)
        XCTAssertTrue(app.staticTexts["stateTimer"].label.hasPrefix("Wake in 50 minutes. Asleep for "), app.staticTexts["stateTimer"].label)
        XCTAssertNil(app.staticTexts["stateTimer"].label.range(of: #"^Wake in \d+:"#, options: .regularExpression), "whole minutes, no seconds")
        XCTAssertTrue(exists(app, "headline"))
        let zoneLabel = app.descendants(matching: .any).matching(identifier: "zoneBar").firstMatch.label
        XCTAssertTrue(zoneLabel.contains("window"), "VoiceOver names the window: \(zoneLabel)")
        XCTAssertTrue(zoneLabel.contains("can wake ") && zoneLabel.contains("must wake "), "and still reads the marks: \(zoneLabel)")
        XCTAssertNotNil(zoneLabel.range(of: #"must wake \d{1,2}:\d{2}"#, options: .regularExpression), "with their times: \(zoneLabel)")
        let shown = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'window' AND identifier != 'zoneBar'")).allElementsBoundByIndex.map { "\($0.identifier): \($0.label)" }
        XCTAssertTrue(shown.isEmpty, "the bar shows no title text: \(shown)")
    }
}
