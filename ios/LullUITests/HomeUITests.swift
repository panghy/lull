import XCTest

final class HomeUITests: LullUITestCase {
    @MainActor func testHomeHasTheTabBarAndNoCueChips() {
        let app = launch()
        for id in ["tab.home", "tab.chat", "logButton", "tab.history", "tab.settings"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: 8), id)
        }
        XCTAssertFalse(app.buttons["cue.yawning"].exists, "no cue chips")
        XCTAssertFalse(app.buttons["settingsButton"].exists, "Settings moved into the bar")
        tap(app, "tab.settings"); XCTAssertTrue(settingsOpened(app))
        tap(app, "tab.history"); XCTAssertTrue(app.descendants(matching: .any)["logList"].firstMatch.waitForExistence(timeout: 8))
        tap(app, "tab.chat"); XCTAssertTrue(app.textFields["chatInput"].waitForExistence(timeout: 8))
        tap(app, "tab.home"); XCTAssertTrue(app.staticTexts["stateTitle"].waitForExistence(timeout: 8))
        // online, several seconds in: no offline line (from testOnlineHomeHasNoOfflineLine, LUL-62 P9; the rules are in OfflineLineTests)
        XCTAssertFalse(app.staticTexts["offlineLine"].waitForExistence(timeout: 2), "never shown while online")
    }

    @MainActor func testWithLastNightInTheLogTheAfternoonIsTheDayRing() {
        for now in ["2026-12-08T14:35", "2026-12-08T19:20"] {
            let app = launch(now: now, extra: ["LULL_LAST_NIGHT": "1"])
            let ring = app.descendants(matching: .any)["dayRing"].firstMatch
            XCTAssertTrue(ring.waitForExistence(timeout: 8))
            XCTAssertEqual(ring.value as? String, "day", "\(now): last night's ring does not show")
            app.terminate()
        }
    }

    @MainActor func testHomeShowsTheNightExactlyWhenThePlanSaysSo() {
        // 12:30 AM, a sleep since 7:45 PM: the clock says night; with the field, the plan decides
        let open = launch(now: "2026-12-08T00:30", extra: ["LULL_PLAN_NIGHT": "open"])
        XCTAssertEqual(open.descendants(matching: .any)["dayRing"].firstMatch.value as? String, "night")
        // "none" (the plan says no night) and an older server without the field (the clock rule) are unit tests (LUL-62 P9):
        // PlanNightTests.testTheModelCanCallAnEveningSleepNoNightAtAll, .testWithoutAPlanTheServersClockRuleApplies and
        // .testTheFieldIsReadAsOpenClosedNullOrAbsent. This launch keeps the ring's `value` wiring.
    }

    @MainActor func testTheRingKeepsItsSizeAndTheActionsStayPinned() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "phone only: on the iPad the status and the zone bar scroll with the ring (they are not pinned): covered by IPadUITests")
        // 55 minutes before the nap's ideal 3:35: the zone bar shows
        let app = launch(now: "2026-12-08T14:40", extra: ["LULL_DECISION": "1"])
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        let full = min(Double(app.windows.firstMatch.frame.width) - 40, 380)   // the ring's own size: the screen less 20 each side
        // the zone bar, with its time marks, is shown once and is pinned with the status: it stays in place when the page scrolls
        let bars = app.descendants(matching: .any).matching(identifier: "zoneBar")
        XCTAssertEqual(bars.count, 1, "one zone bar")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "zoneBarCompact").count, 0, "no second, compact one")
        // a banner or the bar may shrink the ring (never below 230 pt) so its anchor times stay above the pinned section and its soft edge
        let floor = min(full, 230)
        XCTAssertGreaterThanOrEqual(ring.frame.width, floor - 0.5); XCTAssertLessThanOrEqual(ring.frame.width, full + 0.5)
        if bars.firstMatch.isHittable && bars.firstMatch.frame.minY > ring.frame.maxY {
            // there is room: the bar is pinned with the status, under the ring, and stays in place when the page scrolls
            XCTAssertLessThanOrEqual(ring.frame.maxY, bars.firstMatch.frame.minY - 12, "the anchors' times are clear of the pinned section")
            let barY = bars.firstMatch.frame.minY
            app.scrollViews["homeScroll"].swipeUp()
            XCTAssertEqual(bars.firstMatch.frame.minY, barY, accuracy: 1, "the zone bar did not move with the scroll")
            app.scrollViews["homeScroll"].swipeDown()
        } else {
            // a short phone (an SE): the bar scrolls under the ring, below the fold, and the ring's times are above the banner
            XCTAssertLessThan(app.windows.firstMatch.frame.height, 700, "only a short phone moves the bar")
            let banner = app.descendants(matching: .any)["decisionBanner"].firstMatch
            XCTAssertLessThanOrEqual(ring.frame.maxY, banner.frame.minY + 0.5, "the anchors' times are clear of the pinned section")
            app.scrollViews["homeScroll"].swipeUp()
            XCTAssertTrue(bars.firstMatch.waitForExistence(timeout: 2))
            app.scrollViews["homeScroll"].swipeDown()
        }

        // a running feed adds its bar; the actions stay pinned, and the ring's anchors stay clear of what is pinned. The big buttons are hidden
        // while the decision asks: answered, they are back
        tap(app, "decision.let_sleep")
        tap(app, "btn.feeding"); tap(app, "side.left"); closeCard(app)
        XCTAssertTrue(app.descendants(matching: .any)["feedBar"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(ring.frame.width, floor - 0.5); XCTAssertLessThanOrEqual(ring.frame.width, full + 0.5)
        XCTAssertTrue(app.buttons["btn.asleep"].isHittable, "the actions are pinned above the tab bar")
        XCTAssertTrue(app.buttons["feedBar.stop"].isHittable)
        let pinnedTop = [app.descendants(matching: .any)["decisionBanner"].firstMatch, app.descendants(matching: .any)["headline"].firstMatch]
            .filter(\.exists).map(\.frame.minY).min() ?? app.buttons["btn.asleep"].frame.minY
        XCTAssertLessThanOrEqual(ring.frame.maxY, pinnedTop, "the anchors are above the pinned section")
        app.scrollViews["homeScroll"].swipeUp()
        XCTAssertTrue(app.buttons["btn.asleep"].isHittable, "still there after a scroll")
    }

    /// On any phone: a two-line banner. Where the zone bar is pinned it says the time left; where it scrolls under the ring (a short
    /// phone) it does not, so no half-faded line peeks out above the banner. The ring's anchor times stay above the pinned section.
    @MainActor func testWithATallBannerTheRingsTimesShowAndAScrolledZoneBarHasNoTimeLeft() {
        let app = launch(now: "2026-12-08T14:35", extra: ["LULL_DECISION": "putdown"])
        let banner = app.descendants(matching: .any)["decisionBanner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 8))
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        let bar = app.descendants(matching: .any)["zoneBar"].firstMatch
        XCTAssertTrue(bar.exists)
        XCTAssertLessThanOrEqual(ring.frame.maxY, min(banner.frame.minY, bar.frame.minY) + 0.5, "the anchors are above what is pinned")
        if app.windows.firstMatch.frame.width < 380 {   // an SE (375 wide): the bar scrolls under the ring and says no time left
            XCTAssertFalse(app.staticTexts["zoneLeft"].exists, "no half-faded 'opens in' above the banner")
        } else {
            XCTAssertTrue(app.staticTexts["zoneLeft"].exists, "a pinned bar says the time left")
        }
    }

    /// Offline the pulls fail, so the plan is stale: one quiet line, "Plan not refreshed · Try again", its note saying offline. The offline
    /// line steps aside for it.
    @MainActor func testOfflineHomeHasOneQuietLineUnderTheStatus() {
        let app = launch(extra: ["LULL_OFFLINE": "1"])
        let line = app.descendants(matching: .any)["staleLine"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["replanNote"].label, "You're offline. The plan refreshes once you're back.", "VoiceOver reads it")
        XCTAssertFalse(app.staticTexts["offlineLine"].exists, "one line, not two")
        // under the status (the mock offline has no plan, so no status card: under the ring) and above the buttons
        let status = app.descendants(matching: .any)["headline"].firstMatch
        XCTAssertGreaterThan(line.frame.minY, status.exists ? status.frame.maxY - 1 : app.descendants(matching: .any)["dayRing"].firstMatch.frame.minY)
        XCTAssertLessThan(line.frame.maxY, app.buttons["btn.asleep"].frame.minY, "above the buttons")
        XCTAssertFalse(app.descendants(matching: .any)["planStale"].exists, "no banner")
        // a change made offline is kept, and the line stays
        tap(app, "btn.feeding"); tap(app, "side.left"); closeCard(app)
        XCTAssertTrue(app.descendants(matching: .any)["staleLine"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["offlineLine"].exists)
    }

    @MainActor func testWithoutTheBarTheRingKeepsItsSizeAndTheStatusBoxStaysAboveTheButtons() {
        // the status box is the decision banner, the same text at both times (the countdown headline is longer than the other one, and a
        // taller status box shrinks the ring on its own)
        let near = launch(now: "2026-12-08T14:40", extra: ["LULL_DECISION": "1"])   // 55 minutes before the nap's ideal 3:35: the bar
        let ring = near.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertTrue(near.descendants(matching: .any)["zoneBar"].firstMatch.exists)
        // the big buttons are hidden while the decision asks: the card is the bottom of the pinned section
        XCTAssertFalse(near.buttons["btn.asleep"].exists)
        let withBar = ring.frame, boxBottom = near.descendants(matching: .any)["decisionBanner"].firstMatch.frame.maxY
        near.terminate()
        let far = launch(now: "2026-12-08T14:10", extra: ["LULL_DECISION": "1"])   // 85 minutes before it: no bar
        let farRing = far.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(farRing.waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertFalse(far.descendants(matching: .any)["zoneBar"].firstMatch.exists, "no bar")
        let f = farRing.frame
        // the bar's room is not kept: without it the ring is centred in the space there is, so it sits lower (by about half the bar) and
        // never smaller; it stays centred across the page
        XCTAssertEqual(f.midX, withBar.midX, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(f.width, withBar.width - 0.5, "no smaller without the bar")
        XCTAssertGreaterThanOrEqual(f.minY, withBar.minY - 0.5, "the ring moves down, not up, when the bar goes")
        // the status box (the decision card: the buttons are hidden while it asks) stays where it was, at the bottom of the pinned section
        let box = far.descendants(matching: .any)["decisionBanner"].firstMatch
        XCTAssertTrue(box.exists)
        XCTAssertGreaterThanOrEqual(box.frame.minY, f.maxY, "under the ring, not over it")
        XCTAssertEqual(box.frame.maxY, boxBottom, accuracy: 0.5, "the status box does not move")
        // and no bar below the fold either (a short phone scrolls it under the ring when it shows)
        far.scrollViews["homeScroll"].swipeUp()
        XCTAssertFalse(far.descendants(matching: .any)["zoneBar"].firstMatch.exists)
    }

    @MainActor func testTheCountdownHeadlineIsOneLineAndTheRingDoesNotShrinkForIt() {
        let far = launch(now: "2026-12-08T14:30")   // 65 minutes before the nap's ideal 3:35
        let farRing = far.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(farRing.waitForExistence(timeout: 8))
        sleep(1)
        let farFrame = farRing.frame, farHeadline = far.staticTexts["headline"].frame
        let farBar = far.descendants(matching: .any)["zoneBar"].firstMatch.exists
        far.terminate()
        let near = launch(now: "2026-12-08T14:40")   // 55 minutes: the countdown, the longest case (a nap with its length)
        let headline = near.staticTexts["headline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertTrue(headline.label.hasPrefix("Next nap in 55 minutes, around 3:35"), "VoiceOver reads the sentence: \(headline.label)")
        let ring = near.descendants(matching: .any)["dayRing"].firstMatch.frame
        if near.windows.firstMatch.frame.width >= 400 {   // a 17 Pro and wider: one line, as the line beyond the hour
            XCTAssertEqual(headline.frame.height, farHeadline.height, accuracy: 0.5, "one line: \(headline.frame.height) vs \(farHeadline.height)")
            XCTAssertLessThan(headline.frame.height, 30)
        }
        // the zone bar comes within the hour too, and the ring is centred in the space left (it moves up by half the bar): compare the ring
        // where only the headline differs
        let nearBar = near.descendants(matching: .any)["zoneBar"].firstMatch.exists
        if abs(headline.frame.height - farHeadline.height) < 0.5 {
            if nearBar == farBar {
                XCTAssertEqual(ring.width, farFrame.width, accuracy: 0.5, "the ring does not shrink for the countdown")
                XCTAssertEqual(ring.minY, farFrame.minY, accuracy: 0.5)
            } else {
                XCTAssertGreaterThanOrEqual(ring.width, min(farFrame.width, 230) - 0.5, "only the bar may shrink it, never below 230 pt")
            }
        }
    }

    @MainActor func testWithinAnHourOfTheNextNapTheCentreCountsDownAndVoiceOverReadsIt() {
        // the mock's next nap: ideal put-down 3:35; at 2:40 that is 55 minutes away
        let app = launch(now: "2026-12-08T14:40")
        let title = app.staticTexts["stateTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "Nap in")
        // LUL-70: the pill is the awake time (since 1:25), read after the countdown; the window's times are in the zone bar
        XCTAssertEqual(app.descendants(matching: .any)["stateTimer"].firstMatch.label, "Nap in 55 minutes. Awake for 1 hour 15 minutes.")
        XCTAssertTrue(app.staticTexts["headline"].label.hasPrefix("Next nap in 55 minutes, around 3:35"), app.staticTexts["headline"].label)
        // the ring's summary reads the time, as the ring has no now knob (from testTheRingsSummaryReadsTheTimeAsTheRingHasNoNowKnob,
        // LUL-62 P9: the same 2:40 launch)
        let summary = app.descendants(matching: .any)["ringSummary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        // the mock's clock runs on from 2:40
        XCTAssertNotNil(summary.label.range(of: #"^2:4\d PM$"#, options: .regularExpression), "the time only: \(summary.label)")
        // above the centre's own elements, which read the rest once
        XCTAssertLessThanOrEqual(summary.frame.minY, title.frame.minY)
        // the knob is gone: nothing on the ring stands for now but the summary (and the drawn shading's edge)
        XCTAssertFalse(app.descendants(matching: .any)["ring.now"].exists)
        // more than an hour before the nap, the centre shows the elapsed time: RingCentreTests.testMoreThanAnHourAwayItShowsTheElapsedTime
        // (LUL-62 P9: that second launch moved to the unit test)
    }

    /// Screenshots of every Home state (set TEST_RUNNER_LULL_SHOTS_DIR); does nothing otherwise.
    @MainActor func testScreenshotsOfHome() throws {
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        var app = launch(now: "2026-12-08T14:35")
        shot(app, "home-1-awake-window")
        tap(app, "btn.asleep"); tap(app, "confirm.asleep"); sleep(1)
        shot(app, "home-2-asleep")
        app.terminate()
        app = launch(now: "2026-12-08T10:30")
        shot(app, "home-3-awake-far")
        tap(app, "btn.feeding"); tap(app, "side.right"); closeCard(app); sleep(1)
        shot(app, "home-4-running-feed")
        tap(app, "feedBar.pause"); shot(app, "home-5-paused-feed")
        app.terminate()
        app = launch(now: "2026-12-08T14:35", extra: ["LULL_DECISION": "1"])
        _ = app.descendants(matching: .any)["decisionBanner"].firstMatch.waitForExistence(timeout: 8)
        shot(app, "home-6-decision")
        app.terminate()
        app = launch(now: "2026-12-08T02:14")
        tap(app, "btn.asleep"); tap(app, "confirm.asleep"); sleep(1)
        shot(app, "home-7-night")
        app.terminate()
        app = launch(now: "2026-12-08T14:35", extra: ["LULL_OFFLINE": "1"])
        sleep(2)
        shot(app, "home-8-plan-not-refreshed")
        tap(app, "tab.history"); sleep(1); shot(app, "home-9-history")
        tap(app, "tab.settings"); sleep(1); shot(app, "home-11-settings")
        tap(app, "tab.chat"); sleep(1); shot(app, "home-10-chat")
        let chatInput = app.textFields["chatInput"]
        _ = chatInput.waitForExistence(timeout: 5); chatInput.tap(); chatInput.typeText("he is a bit grumpy today")
        shot(app, "home-12-chat-keyboard")
    }

    @MainActor func testFlaggedPlanNoteShowsOnHome() {
        let app = launch(extra: ["LULL_PLAN_NOTE": "Wake windows look long for his age."])
        XCTAssertTrue(exists(app, "planNote", timeout: 8))
    }

    /// The header (the baby chip) stays put, there is no "Today" heading, and the ring sits under the chip.
    @MainActor func testHomeHeaderIsPinnedWithNoTodayHeadingAndTheRingIsHigh() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        let chip = app.buttons["babyChip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Today"].exists, "no Today heading")
        XCTAssertFalse(app.descendants(matching: .any)["todayTitle"].exists)
        let before = chip.frame
        app.scrollViews["homeScroll"].swipeUp()
        XCTAssertEqual(chip.frame.minY, before.minY, accuracy: 1, "the header does not scroll")
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        app.scrollViews["homeScroll"].swipeDown()
        // the ring is under the header, centred between it and the status (HomeLayoutTests checks the centring)
        XCTAssertGreaterThanOrEqual(ring.frame.minY, before.maxY - 0.5, "the ring is under the header")
        XCTAssertLessThan(ring.frame.minY, app.buttons["btn.asleep"].frame.minY, "and above the buttons")
    }

    /// The sky behind Home: it is drawn (the debug probe says which scene), hidden from VoiceOver, and the ring and the buttons take
    /// taps through it. Logging a nap changes the scene; the other tabs have no ambient sky.
    @MainActor func testTheAmbientBackdropIsBehindHomeHiddenAndTakesNoTaps() {
        let app = launch(extra: ["LULL_BACKDROP_PROBE": "1", "LULL_RING_FEEDS": "1"])
        let probe = app.staticTexts["ambientBackdrop.probe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 8))
        XCTAssertTrue(probe.label.hasPrefix("dayAwake, live 15 fps"), probe.label)
        XCTAssertFalse(app.descendants(matching: .any)["ambientBackdrop"].exists, "hidden from VoiceOver")
        // a tap on the ring reaches the ring
        tap(app, "ring.entries")
        XCTAssertTrue(app.staticTexts["ringEntries.header"].waitForExistence(timeout: 5), "the ring took the tap")
        let outside = app.otherElements["PopoverDismissRegion"]
        if outside.exists { outside.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap() }
        XCTAssertTrue(app.staticTexts["ringEntries.header"].waitForNonExistence(timeout: 5))
        // and the buttons: Asleep, then the scene is a nap
        tap(app, "btn.asleep"); tap(app, "confirm.asleep")
        let nap = NSPredicate(format: "label BEGINSWITH 'dayNap'")
        expectation(for: nap, evaluatedWith: probe); waitForExpectations(timeout: 5)
        tap(app, "tab.settings")
        XCTAssertTrue(probe.waitForNonExistence(timeout: 5), "only Home has the ambient sky")
        XCTAssertFalse(probe.waitForExistence(timeout: 1), "and it does not come back")
    }

    /// At night the feed shows tonight, then the day the night belongs to ("Earlier today" before midnight, "Yesterday" after), each
    /// with its own summary of the milk, the breastfeeding time and the diapers.
    @MainActor func testAtNightTheFeedShowsTonightThenTheDay() {
        for (now, dayTitle) in [("2026-12-08T21:00", "EARLIER TODAY"), ("2026-12-09T02:14", "YESTERDAY")] {
            let app = launch(now: now, extra: ["LULL_EVENING": "1"])
            XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 10))
            app.swipeLeft()
            let tonight = app.descendants(matching: .any)["timeline.heading.earlier"].firstMatch
            let day = app.descendants(matching: .any)["timeline.heading.day"].firstMatch
            XCTAssertTrue(tonight.waitForExistence(timeout: 5)); XCTAssertEqual(tonight.label.uppercased(), "EARLIER TONIGHT")
            XCTAssertTrue(day.exists, "the day before the night"); XCTAssertEqual(day.label.uppercased(), dayTitle)
            XCTAssertLessThan(tonight.frame.minY, day.frame.minY, "tonight first")
            let summaries = app.staticTexts.matching(identifier: "timeline.summary").allElementsBoundByIndex.map(\.label)
            XCTAssertTrue(summaries.contains("210 ml taken · breast 15 min · 2 diapers"), "\(summaries)")
            // nothing planned before the morning: Coming up holds only the pinned Now row (LUL-70)
            let nowRow = app.descendants(matching: .any)["timeline.now"].firstMatch
            XCTAssertTrue(nowRow.exists, "the Now row"); XCTAssertTrue(nowRow.label.hasPrefix("Asleep now, since "), nowRow.label)
            let planned = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'timeline.plan-' OR identifier BEGINSWITH 'timeline.predicted-'"))
            XCTAssertEqual(planned.count, 0, "nothing planned before the morning")
            app.terminate()
        }
    }

    /// Swipe left: today's feed, newest first, with page dots; swipe right: the ring again.
    @MainActor func testSwipeLeftShowsTodaysFeedNewestFirstWithPageDots() {
        let app = launch(extra: ["LULL_BABIES": "2"])
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["pageDots"].exists, "the page dots are above the bar")
        XCTAssertFalse(app.descendants(matching: .any)["todayTimeline"].firstMatch.isHittable, "the feed is the second page")
        app.swipeLeft()
        let feed = app.descendants(matching: .any)["todayTimeline"].firstMatch
        XCTAssertTrue(feed.waitForExistence(timeout: 5)); XCTAssertTrue(feed.isHittable)
        // Coming up (the Now row pinned first, LUL-70), then Earlier today with its summary, the wake-up last
        let up = app.descendants(matching: .any)["timeline.heading.comingUp"].firstMatch
        let earlier = app.descendants(matching: .any)["timeline.heading.earlier"].firstMatch
        let wake = app.descendants(matching: .any)["timeline.wake"].firstMatch
        XCTAssertTrue(up.exists, "Coming up"); XCTAssertTrue(earlier.exists, "Earlier today")
        XCTAssertEqual(earlier.label.uppercased(), "EARLIER TODAY")
        XCTAssertTrue(app.staticTexts["timeline.summary"].exists, "the day's summary")
        let nowRow = app.descendants(matching: .any)["timeline.now"].firstMatch
        XCTAssertTrue(nowRow.exists, "the Now row"); XCTAssertTrue(nowRow.label.hasPrefix("Awake now, since 1:25 pm, "), nowRow.label)
        XCTAssertLessThan(up.frame.minY, nowRow.frame.minY); XCTAssertLessThan(nowRow.frame.minY, earlier.frame.minY, "first in Coming up")
        XCTAssertLessThan(up.frame.minY, earlier.frame.minY, "Coming up first")
        if !wake.exists { feed.swipeUp() }
        XCTAssertTrue(wake.waitForExistence(timeout: 3), "wake row")
        XCTAssertLessThan(earlier.frame.minY, wake.frame.minY, "the wake-up is in Earlier today")
        XCTAssertTrue(app.buttons["babyChip"].firstMatch.exists, "the header is on this page too")
        app.swipeRight()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["btn.asleep"].isHittable, "back on the ring")
    }

    /// LUL-71: the "Earlier today" summary sits on its own line under its heading on every width. On the 6.9" iPhone (440 pt) it ran on
    /// the heading's line, across the ambient sun. Run it on the iPhone 17 Pro Max (440 pt: fails before the fix) and the 17 Pro (402 pt).
    @MainActor func testTheEarlierTodaySummarySitsUnderItsHeadingOnEveryWidth() {
        let app = launch()
        XCTAssertTrue(app.descendants(matching: .any)["dayRing"].firstMatch.waitForExistence(timeout: 10))
        app.swipeLeft()
        let heading = app.descendants(matching: .any)["timeline.heading.earlier"].firstMatch
        let summary = app.staticTexts["timeline.summary"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5), "Earlier today")
        XCTAssertTrue(summary.exists, "the day's summary")
        keepLayoutShot("earlier-today")   // kept for the design review (LUL-80), before the checks so a failure keeps it too
        XCTAssertGreaterThanOrEqual(summary.frame.minY, heading.frame.maxY - 1, "under the heading: \(heading.frame) \(summary.frame)")
        XCTAssertEqual(summary.frame.minX, heading.frame.minX, accuracy: 2, "at the heading's left: \(heading.frame) \(summary.frame)")
    }

    /// The question card's swipe-to-skip keeps working inside the Home pager: the card skips and the page stays on the ring.
    @MainActor func testSwipingTheQuestionCardSkipsItAndTheRingStaysOnScreen() {
        let app = launch(extra: ["LULL_QUESTION": "1"])
        let card = app.descendants(matching: .any)["questionCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let before = app.staticTexts.matching(NSPredicate(format: "identifier == 'questionCard'")).count
        let firstText = card.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|")
        // a slow drag, like a thumb (a flick would also turn the page)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.2)).press(forDuration: 0.1, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.2)))
        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 5))
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(ring.frame.minX >= -1 && ring.frame.maxX <= screen.width + 1, "the page stays on the ring: \(ring.frame)")
        XCTAssertFalse(app.descendants(matching: .any)["todayTimeline"].firstMatch.isHittable, "not the feed page")
        let nowCard = app.descendants(matching: .any)["questionCard"].firstMatch
        let nowText = nowCard.exists ? nowCard.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|") : ""
        XCTAssertNotEqual(nowText, firstText, "the question was skipped (it moved on or went away); before \(before)")
    }

    /// LUL-70 #8: "Feed now" counts the time since the last feed began (the 1:40 bottle), and VoiceOver reads it with the awake time
    /// (since the nap ended at 1:25) that the pill shows.
    @MainActor func testFeedNowCountsSinceTheLastFeedAndReadsTheAwakeTime() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "due"])
        let title = app.staticTexts["stateTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "Feed now")
        let timer = app.descendants(matching: .any)["stateTimer"].firstMatch
        XCTAssertTrue(timer.waitForExistence(timeout: 5))
        XCTAssertTrue(timer.label.hasPrefix("Feed now. 30 minutes since last feed. Awake 4"), timer.label)
        XCTAssertTrue(timer.label.hasSuffix(" minutes."), timer.label)
    }
}
