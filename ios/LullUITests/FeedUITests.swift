import XCTest

final class FeedUITests: LullUITestCase {
    /// Feeding opened from the + Log menu has a way back to the menu; opened from the Feeding button it has none. The card's main action
    /// sits clear of the home indicator (its height counts the bottom safe area), and the stir signs are 44 pt tap targets.
    @MainActor func testFeedingFromTheLogMenuGoesBackToTheMenu() {
        let app = launch()
        tap(app, "logButton"); tap(app, "tile.feed")
        XCTAssertTrue(app.otherElements["card.feed"].waitForExistence(timeout: 5))
        tap(app, "card.back")
        XCTAssertTrue(app.buttons["tile.diaper"].waitForExistence(timeout: 5), "back on the menu")
        tap(app, "tile.feed")
        XCTAssertTrue(app.buttons["card.back"].waitForExistence(timeout: 5))
        closeCard(app)
        tap(app, "btn.feeding")
        XCTAssertTrue(app.otherElements["card.feed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["card.back"].exists, "from Feeding: no menu to go back to")
        closeCard(app)
        tap(app, "btn.asleep")
        let action = app.buttons["confirm.asleep"], window = app.windows.firstMatch.frame
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        let clear = Self.bottomClearance(window)
        XCTAssertLessThan(action.frame.maxY, window.maxY - clear, "above the home indicator: \(action.frame.maxY) of \(window.maxY)")
        tap(app, "confirm.asleep")
        let stirring = app.buttons["btn.stirring"]
        XCTAssertTrue(stirring.waitForExistence(timeout: 8))
        let deadline = Date().addingTimeInterval(16)
        while !stirring.isEnabled && Date() < deadline { usleep(200_000) }
        stirring.tap()
        let chip = app.buttons["stirDetail.crying"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.waitForSettledFrame()
        app.buttons["stir.log"].waitForSettledFrame()
        XCTAssertGreaterThanOrEqual(chip.frame.height, 44, "a 44 pt tap target")
        XCTAssertLessThan(app.buttons["stir.log"].frame.maxY, window.maxY - clear)
    }

    /// Feeding opens the same card: "FEEDING · h:mm", the fields scroll, Cancel and Log feed stay pinned; Log feed records every field.
    @MainActor func testTheFeedingCardIsTheSharedCardAndLogsEveryField() {
        let app = launch()
        tap(app, "btn.feeding")
        XCTAssertTrue(app.otherElements["card.feed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.eyebrow"].label.hasPrefix("FEEDING · "), app.staticTexts["card.eyebrow"].label)
        app.segmentedControls["feedKind"].buttons["Bottle"].tap()
        tap(app, "ml.90")
        tap(app, "milk.breast milk")
        let unfinished = app.switches["didntFinish"]
        if !unfinished.isHittable { app.swipeUp() }
        unfinished.switches.firstMatch.exists ? unfinished.switches.firstMatch.tap() : unfinished.tap()
        if !app.buttons["offered.plus"].isHittable { app.swipeUp() }
        // Offered starts from the last amount used (remembered between runs): read it, then two steps of 5 ml
        let start = Int(app.staticTexts["offered.value"].label.replacingOccurrences(of: " ml", with: "")) ?? 0
        tap(app, "offered.plus"); tap(app, "offered.plus")
        if !app.buttons["when.minus5"].isHittable { app.swipeDown() }
        tap(app, "when.minus5")
        let log = app.buttons["bottle.save"]
        XCTAssertTrue(log.isHittable, "pinned: visible after scrolling")
        XCTAssertEqual(log.label, "Log bottle · 90 ml", "the main action says what it logs")
        XCTAssertGreaterThan(log.frame.width, app.otherElements["card.feed"].frame.width * 0.8, "one full-width main action")
        log.tap()
        tap(app, "tab.history")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'logRow.feed_bottle' AND label CONTAINS '90 ml'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("breast milk") && row.label.contains("2:05 PM"), row.label)
        row.tap()   // what was offered is in the editor
        if !app.staticTexts["editOffered.value"].waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertEqual(app.staticTexts["editOffered.value"].label, "\(start + 10) ml")
    }

    // MARK: Back asleep, Night waking and Up for the day

    @MainActor func testBottleFromThePlusSheetWithUndo() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.feed")
        tap(app, "feedKind")  // the switch: Breast | Bottle
        app.buttons["Bottle"].firstMatch.tap()
        tap(app, "ml.90")
        tap(app, "ml.plus")
        XCTAssertEqual(app.staticTexts["ml.value"].label, "95 ml")
        tap(app, "bottle.save")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Bottle saved")
        tap(app, "undo")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForNonExistence(timeout: 2))
    }

    @MainActor func testFeedingOpensOnTheKindUsedLast() {
        let app = launch()
        tap(app, "btn.feeding")
        XCTAssertTrue(app.buttons["side.left"].waitForExistence(timeout: 5), "the first time: Breast")
        closeCard(app)
        tap(app, "logButton"); tap(app, "tile.feed")
        app.buttons["Bottle"].firstMatch.tap()
        tap(app, "bottle.save")
        XCTAssertTrue(app.staticTexts["savedLine"].waitForExistence(timeout: 5))
        tap(app, "btn.feeding")
        XCTAssertTrue(app.staticTexts["ml.value"].waitForExistence(timeout: 5), "Feeding opens on Bottle, as it was used last")
        app.buttons["Breast"].firstMatch.tap()
        XCTAssertTrue(app.buttons["side.left"].waitForExistence(timeout: 5), "and Breast is one tap away")
    }

    /// LUL-84: the app's Live Activity readout (LULL_LA_READOUT, debug builds on the mock server): "running=N phases=... enabled=1
    /// system=1 error=...", polled until `until` holds or the time is up; returns the last value read.
    @MainActor func liveActivity(_ app: XCUIApplication, timeout: TimeInterval = 8, until: (String) -> Bool) -> String {
        let e = app.descendants(matching: .any)["liveActivityReadout"].firstMatch
        let end = Date().addingTimeInterval(timeout)
        var v = ""
        repeat {
            v = (e.exists ? e.value as? String : nil) ?? ""
            if until(v) { return v }
            usleep(250_000)
        } while Date() < end
        return v
    }

    /// The breast timer, and its Live Activity (LUL-84): a card for the feed while it runs, none for it after Done, and no request
    /// ActivityKit refused. Other cards (another phase, a card left from an earlier test) may run beside it, so it looks for the feed's.
    @MainActor func testBreastTimerFromFeedingSwitchPauseAndDone() {
        let app = launch(extra: ["LULL_LA_READOUT": "1"])
        tap(app, "btn.feeding")
        tap(app, "side.left")
        XCTAssertTrue(app.staticTexts["feed.timer"].waitForExistence(timeout: 5))
        let during = liveActivity(app) { $0.contains("feed_breast") }
        XCTAssertTrue(during.contains("feed_breast"), "the feed's Live Activity is running: \(during)")
        XCTAssertEqual(during.components(separatedBy: "feed_breast").count - 1, 1, "one card for the feed: \(during)")
        XCTAssertTrue(during.hasSuffix("error=none"), "ActivityKit started it: \(during)")
        tap(app, "side.right")   // switch side
        tap(app, "side.right")   // the running side: pause
        XCTAssertTrue(app.staticTexts["feed.paused"].waitForExistence(timeout: 5))
        tap(app, "side.right")   // go on
        XCTAssertTrue(app.staticTexts["feed.paused"].waitForNonExistence(timeout: 2))
        XCTAssertFalse(app.staticTexts["feed.paused"].waitForExistence(timeout: 1), "and it does not come back")
        tap(app, "feed.done")
        XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake")
        let after = liveActivity(app) { !$0.isEmpty && !$0.contains("feed_breast") }
        XCTAssertFalse(after.isEmpty, "the readout is there")
        XCTAssertFalse(after.contains("feed_breast"), "no card for the feed after Done: \(after)")
        XCTAssertTrue(after.hasSuffix("error=none"), after)
    }

    @MainActor func testTheTimerOpensTheSameFromThePlusTile() {
        let app = launch()
        tap(app, "btn.feeding")
        tap(app, "side.left")
        XCTAssertTrue(app.staticTexts["feed.timer"].waitForExistence(timeout: 5))
        closeCard(app)
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Awake", "Home stays Awake: the feed adds its bar")
        XCTAssertTrue(app.descendants(matching: .any)["feedBar"].firstMatch.waitForExistence(timeout: 5))
        tap(app, "logButton")
        XCTAssertTrue(app.buttons["tile.feed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tile.feed"].label.contains("timer running"), "the Feed tile says the timer runs: \(app.buttons["tile.feed"].label)")
        tap(app, "tile.feed")
        XCTAssertTrue(app.staticTexts["feed.timer"].waitForExistence(timeout: 5), "the same timer")
    }

    @MainActor func testDiaperIsOneTapWithUndo() {
        let app = launch()
        tap(app, "logButton")
        tap(app, "tile.diaper")
        tap(app, "diaper.dirty")
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Diaper saved")
        tap(app, "undo")
        tap(app, "tab.history")
        XCTAssertFalse(app.buttons["logRow.diaper"].waitForExistence(timeout: 2), "undone")
    }

    @MainActor func testAPredictedBottlesLogItOpensTheFeedingCardPrefilledAndLogFeedLogsIt() {
        // LUL-137: predicted bottle volumes require >= 3 live bottles in the last 7 days
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1", "LULL_BOTTLE_HISTORY": "3"])
        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        XCTAssertTrue(ghosts.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(ghosts.count, 2, "the bottle and the breast feed")
        let bottle = ghosts.element(boundBy: 0)
        XCTAssertEqual(bottle.label, "Predicted bottle, about 120 millilitres, most likely 2:35 PM", "no window: no between")
        XCTAssertEqual(app.staticTexts["stateTitle"].label, "Feed in", "no nap within the hour: the centre counts down to the feed")
        bottle.tap()
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.label, "Bottle, in about 25 min")
        // the ring cards' one look: the time and the amount (no window), the reason, and one action
        XCTAssertTrue(app.descendants(matching: .any)["card.predicted"].firstMatch.exists)
        XCTAssertEqual(app.staticTexts["predictedFeed.summary"].label, "~2:35 PM for ~120 ml")
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.why"].firstMatch.exists)
        XCTAssertFalse(app.buttons["predictedFeed.notNow"].exists, "no Not now: drag it down")
        XCTAssertFalse(app.buttons["Not now"].exists)
        let log = app.buttons["predictedFeed.log"]
        XCTAssertEqual(log.label, "Log this bottle")
        log.tap()
        // the usual Feeding card, prefilled: on Bottle, with the amount to offer; nothing logged yet
        XCTAssertTrue(app.descendants(matching: .any)["card.feed"].firstMatch.waitForExistence(timeout: 5), "the Feeding card")
        XCTAssertTrue(app.segmentedControls["feedKind"].buttons["Bottle"].isSelected, "on Bottle")
        XCTAssertEqual(app.staticTexts["ml.value"].label, "120 ml", "the predicted amount")
        XCTAssertEqual(ghosts.count, 2, "nothing logged until Log feed")
        tap(app, "bottle.save")
        // logged: the bottle's ghost is gone (the feed covers it), a real badge is there
        XCTAssertTrue(app.descendants(matching: .any)["card.feed"].firstMatch.waitForNonExistence(timeout: 2))
        let deadline = Date().addingTimeInterval(5)
        while ghosts.count != 1 && Date() < deadline { usleep(300_000) }
        XCTAssertEqual(ghosts.count, 1, "the bottle's ghost goes")
        XCTAssertTrue(app.descendants(matching: .any)["ring.entry"].firstMatch.exists || app.descendants(matching: .any)["ring.entries"].firstMatch.exists)
    }

    @MainActor func testDismissingThePrefilledFeedingCardLogsNothing() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1"])
        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        XCTAssertTrue(ghosts.firstMatch.waitForExistence(timeout: 8))
        let entriesBefore = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ring.entr'")).count
        ghosts.element(boundBy: 0).tap()
        tap(app, "predictedFeed.log")
        let card = app.descendants(matching: .any)["card.feed"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.swipeDown(velocity: .fast)
        XCTAssertTrue(card.waitForNonExistence(timeout: 2) || !card.isHittable, "closed")
        sleep(1)
        XCTAssertEqual(ghosts.count, 2, "the ghost stays: nothing was logged")
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ring.entr'")).count, entriesBefore, "no new feed")
    }

    @MainActor func testAnOverdueFeedSaysFeedNow() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "due"])
        let title = app.staticTexts["stateTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "Feed now")
        let ghost = app.descendants(matching: .any).matching(identifier: "ring.predicted").firstMatch
        XCTAssertTrue(ghost.label.hasPrefix("Feed now: bottle"), ghost.label)
        ghost.tap()
        XCTAssertEqual(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.waitForExistence(timeout: 5) ? app.descendants(matching: .any)["predictedFeed.title"].firstMatch.label : "", "Bottle, now")
    }

    @MainActor func testLogItOnAPredictedBreastFeedOpensTheFeedSheet() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1"])
        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        XCTAssertTrue(ghosts.firstMatch.waitForExistence(timeout: 8))
        ghosts.element(boundBy: 1).tap()   // it sits on the planned nap: the badge takes the tap
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["predictedFeed.title"].firstMatch.label.hasPrefix("Breast feed, in about"))
        XCTAssertEqual(app.buttons["predictedFeed.log"].label, "Log this breast feed")
        app.buttons["predictedFeed.log"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["feedKind"].waitForExistence(timeout: 5), "the feed sheet, to start the timer")
    }

    @MainActor func testTheRunningFeedBarSwitchPauseStopAndUndo() {
        let app = launch()
        tap(app, "btn.feeding")
        tap(app, "side.left")
        closeCard(app)   // "Close": the timer keeps running
        XCTAssertTrue(app.descendants(matching: .any)["feedBar"].firstMatch.waitForExistence(timeout: 5), "the bar shows while a feed runs")
        tap(app, "feedBar.switch")
        tap(app, "feedBar.pause")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'paused'")).firstMatch.waitForExistence(timeout: 5))
        tap(app, "feedBar.pause") // go on
        tap(app, "feedBar.stop")
        XCTAssertEqual(app.staticTexts["savedLine"].label, "Feed saved")
        XCTAssertFalse(app.descendants(matching: .any)["feedBar"].firstMatch.exists, "stopped")
        tap(app, "undo")
        XCTAssertTrue(app.descendants(matching: .any)["feedBar"].firstMatch.waitForExistence(timeout: 5), "undo puts the feed back to running")
    }

    @MainActor func testScreenshotsOfTheLogSheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = launch(now: "2026-12-08T14:50")
        shot(app, "log-0-home")
        tap(app, "logButton"); shot(app, "log-1-tiles")
        tap(app, "tile.feed")
        shot(app, "log-2-feed-breast")
        app.buttons["Bottle"].firstMatch.tap(); tap(app, "ml.90"); shot(app, "log-3-feed-bottle")
        tap(app, "didntFinish"); shot(app, "log-4-bottle-not-finished")
        app.buttons["Breast"].firstMatch.tap(); tap(app, "feed.past"); shot(app, "log-5-past-feed")
        tap(app, "feed.timerMode"); tap(app, "side.left"); sleep(2); shot(app, "log-6-breast-running")
        tap(app, "side.right"); tap(app, "side.right"); shot(app, "log-7-breast-paused")
        tap(app, "feed.done")
        tap(app, "logButton"); tap(app, "tile.diaper"); shot(app, "log-8-diaper")
        tap(app, "logBack"); tap(app, "tile.sleep"); shot(app, "log-9-sleep")
        tap(app, "stillAsleep"); shot(app, "log-10-sleep-past")
        tap(app, "card.back"); app.descendants(matching: .any)["logMenu"].firstMatch.swipeDown()   // no Cancel: a swipe closes it
        tap(app, "btn.asleep"); shot(app, "log-11-confirm-asleep"); tap(app, "confirm.asleep")
        tap(app, "btn.awake"); shot(app, "log-12-confirm-awake"); tap(app, "confirm.awake")
        shot(app, "log-13-home-after")
    }
}
