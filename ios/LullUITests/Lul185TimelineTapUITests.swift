import XCTest

/// LUL-185: tapping the Now row opens the last sleep's editor (updating live on save); tapping Coming up rows
/// opens their planned sleep or predicted feed ring card (sheet on iPhone, row-anchored popover on iPad/Duo)
/// with Ask -> Chat and Log it -> prefilled Feeding card chaining, while overdue dream feed Skip keeps working.
final class Lul185TimelineTapUITests: LullUITestCase {
    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor private func launchApp(now: String = "2026-12-08T14:10", extra: [String: String] = [:],
                                      size: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }

    @MainActor private func swipeToTimeline(_ app: XCUIApplication) {
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 10))
        app.swipeLeft()
        XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 5))
    }

    @MainActor private func flip(_ s: XCUIElement) {
        s.switches.firstMatch.exists ? s.switches.firstMatch.tap() : s.tap()
    }

    @MainActor private func dismissPopover(_ app: XCUIApplication) {
        let outside = app.otherElements["PopoverDismissRegion"]
        if outside.exists {
            outside.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.25)).tap()
        }
    }

    @MainActor func testAwakeNowRowOpensLastSleepEditor() {
        let app = launch(extra: ["LULL_SCREENSHOT": "1"])
        swipeToTimeline(app)
        let nowRow = el(app, "timeline.now")
        XCTAssertTrue(nowRow.waitForExistence(timeout: 5))
        XCTAssertTrue(nowRow.label.hasPrefix("Awake now, since 1:25 PM, "), nowRow.label)

        // Tapping Awake now opens the last ended sleep (12:05 PM – 1:25 PM, 1 h 20 min).
        nowRow.tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5), "sleep editor opens")
        XCTAssertEqual(app.staticTexts["sleepSummary"].label, "Slept 1 h 20 min")
        tap(app, "closeEvent")
        XCTAssertTrue(app.buttons["saveEvent"].waitForNonExistence(timeout: 3))

        // Log a real UUID sleep via Log sheet (1:55 PM – 2:05 PM) so MockAPIClient accepts an edit,
        // then edit it from Now and verify Now's "since" time updates live.
        app.swipeRight()
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 5))
        tap(app, "logButton"); tap(app, "tile.sleep")
        let still = app.switches["stillAsleep"]
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        flip(still)
        tap(app, "start.minus5"); tap(app, "start.minus5"); tap(app, "start.minus5")
        tap(app, "end.minus5")
        tap(app, "sleep.save")
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 5))

        app.swipeLeft()
        XCTAssertTrue(nowRow.waitForExistence(timeout: 5))
        XCTAssertTrue(nowRow.label.hasPrefix("Awake now, since 2:05 PM, "), nowRow.label)
        nowRow.tap()
        XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5))
        tap(app, "end.minus5")
        tap(app, "saveEvent")
        XCTAssertTrue(app.buttons["saveEvent"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.waitUntil(timeout: 5) { nowRow.exists && nowRow.label.hasPrefix("Awake now, since 2:00 PM, ") },
                      "Now row should update live after saving the sleep edit: \(nowRow.label)")
    }

    @MainActor func testComingUpNextNapOpensPlannedCardAndAskOpensChat() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1", "LULL_BOTTLE_HISTORY": "3"])
        swipeToTimeline(app)
        let napRow = app.buttons["timeline.plan-p-n3"]
        XCTAssertTrue(napRow.waitForExistence(timeout: 5), "Next nap row should be a button")
        napRow.tap()

        XCTAssertTrue(el(app, "card.planned").waitForExistence(timeout: 5), "planned sleep card opens")
        XCTAssertEqual(app.staticTexts["ringCard.title"].label, "Next nap")
        XCTAssertTrue(app.staticTexts["ringCard.summary"].label.hasPrefix("~3:35 PM for ~"), app.staticTexts["ringCard.summary"].label)
        XCTAssertTrue(app.staticTexts["ringCard.why"].exists)

        tap(app, "ringCard.ask")
        let input = app.textFields["chatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Ask opens Chat")
        let text = (input.value as? String) ?? ""
        XCTAssertTrue(text.hasPrefix("About the nap at about 3:35 PM (about"), text)
        XCTAssertFalse(el(app, "card.planned").exists)
    }

    @MainActor func testComingUpBottleOpensPredictedCardAndLogOpensPrefilledFeeding() {
        let app = launch(extra: ["LULL_FEED_PREDICTIONS": "1", "LULL_BOTTLE_HISTORY": "3"])
        swipeToTimeline(app)
        let bottleRow = app.buttons["timeline.predicted-feed-1"]
        XCTAssertTrue(bottleRow.waitForExistence(timeout: 5), "Bottle row should be a button")
        bottleRow.tap()

        XCTAssertTrue(el(app, "card.predicted").waitForExistence(timeout: 5), "predicted feed card opens")
        let title = el(app, "predictedFeed.title")
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertTrue(title.label.hasPrefix("Bottle, in about"), title.label)
        let log = app.buttons["predictedFeed.log"]
        XCTAssertTrue(log.exists)
        log.tap()

        XCTAssertTrue(el(app, "card.feed").waitForExistence(timeout: 5), "Log it opens the Feeding card")
        XCTAssertTrue(app.segmentedControls["feedKind"].buttons["Bottle"].isSelected, "prefilled on Bottle")
        XCTAssertEqual(app.staticTexts["ml.value"].label, "120 ml")
    }

    @MainActor func testOverdueDreamFeedRowOpensCardAndSkipStillSkips() {
        let app = launch(now: "2026-12-08T04:10", extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1", "LULL_BOTTLE_HISTORY": "3"])
        swipeToTimeline(app)
        let dfRow = app.buttons["timeline.predicted-p-df"]
        let skip = app.buttons["timeline.skipDreamFeed"]
        XCTAssertTrue(dfRow.waitForExistence(timeout: 5), "overdue dream feed row should be tappable")
        XCTAssertTrue(skip.waitForExistence(timeout: 5), "Skip button sits beside the row")

        dfRow.tap()
        XCTAssertTrue(el(app, "card.predicted").waitForExistence(timeout: 5), "tapping overdue dream feed opens its card")
        XCTAssertEqual(el(app, "predictedFeed.title").label, "Dream feed, overdue")
        closeCard(app)

        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        XCTAssertTrue(dfRow.waitForNonExistence(timeout: 5), "Skip removes the overdue dream feed row")
        XCTAssertTrue(skip.waitForNonExistence(timeout: 3))
    }

    @MainActor func testPadComingUpRowsOpenPopoversAnchoredToRow() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad simulator only")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }

        let app = launchApp(extra: ["LULL_FEED_PREDICTIONS": "1", "LULL_BOTTLE_HISTORY": "3"])
        XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 5))
        XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 8))

        // 1. Planned nap row opens as a popover anchored near the timeline column.
        let napRow = app.buttons["timeline.plan-p-n3"]
        XCTAssertTrue(napRow.waitForExistence(timeout: 5))
        let napFrame = napRow.waitForSettledFrame()
        napRow.tap()
        let napPopover = app.popovers.firstMatch
        XCTAssertTrue(napPopover.waitForExistence(timeout: 5), "planned nap opens as a popover on iPad")
        XCTAssertTrue(app.staticTexts["ringCard.title"].waitForExistence(timeout: 3))
        XCTAssertGreaterThan(napPopover.frame.maxX, napFrame.minX - 60,
                             "popover should anchor to the right-column timeline row (\(napFrame)), not the left ring: \(napPopover.frame)")
        dismissPopover(app)
        XCTAssertTrue(app.staticTexts["ringCard.title"].waitForNonExistence(timeout: 3))

        // 2. Predicted bottle row opens as a popover and Log it chains to the prefilled Feeding card.
        let bottleRow = app.buttons["timeline.predicted-feed-1"]
        XCTAssertTrue(bottleRow.waitForExistence(timeout: 5))
        let bottleFrame = bottleRow.waitForSettledFrame()
        bottleRow.tap()
        let bottlePopover = app.popovers.firstMatch
        XCTAssertTrue(bottlePopover.waitForExistence(timeout: 5), "predicted feed opens as a popover on iPad")
        XCTAssertTrue(el(app, "predictedFeed.title").waitForExistence(timeout: 3))
        XCTAssertGreaterThan(bottlePopover.frame.maxX, bottleFrame.minX - 60,
                             "popover should anchor to the right-column timeline row (\(bottleFrame)), not the left ring: \(bottlePopover.frame)")
        app.buttons["predictedFeed.log"].tap()
        XCTAssertTrue(el(app, "card.feed").waitForExistence(timeout: 5), "Log it opens the prefilled Feeding card from popover")
        XCTAssertEqual(app.staticTexts["ml.value"].label, "120 ml")
    }

    /// Opt-in P&D visual verification screenshots (LULL_SHOT_DIR=/path); pre-skipped in all normal gate runs.
    @MainActor func testVisualShots() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["LULL_SHOT_DIR"] == nil, "LULL_SHOT_DIR not set")
        guard let dir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("LULL_SHOT_DIR empty")
        }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) {
            usleep(600_000)
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }

        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            defer { XCUIDevice.shared.orientation = .portrait }

            // iPad Air landscape: planned row popover + predicted row popover
            var app = launchApp(extra: ["LULL_FEED_PREDICTIONS": "1", "LULL_BOTTLE_HISTORY": "3", "LULL_SCREENSHOT": "1"])
            XCTAssertTrue(app.waitForOrientation(landscape: true, timeout: 5))
            XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 8))
            tap(app, "timeline.plan-p-n3")
            XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 5))
            shot(app, "ipad-landscape-planned-popover")
            dismissPopover(app)
            XCTAssertTrue(app.staticTexts["ringCard.title"].waitForNonExistence(timeout: 3))
            tap(app, "timeline.predicted-feed-1")
            XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 5))
            shot(app, "ipad-landscape-predicted-popover")
            app.terminate()

            // Unfolded Duo (951x669) popover
            app = launchApp(extra: ["LULL_WINDOW": "951x669", "LULL_FEED_PREDICTIONS": "1", "LULL_BOTTLE_HISTORY": "3", "LULL_SCREENSHOT": "1"])
            XCTAssertTrue(el(app, "todayTimeline").waitForExistence(timeout: 8))
            tap(app, "timeline.plan-p-n3")
            XCTAssertTrue(app.popovers.firstMatch.waitForExistence(timeout: 5))
            shot(app, "duo-unfolded-popover")
            app.terminate()
        } else {
            // 1. iPhone day: timeline, Now -> editor, Next nap -> card, Bedtime -> card, Bottle -> card -> Log -> Feeding
            var app = launchApp(extra: ["LULL_FEED_PREDICTIONS": "1", "LULL_BOTTLE_HISTORY": "3", "LULL_SCREENSHOT": "1"])
            swipeToTimeline(app)
            shot(app, "iphone-day-timeline")

            tap(app, "timeline.now")
            XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5))
            shot(app, "iphone-day-now-editor")
            tap(app, "closeEvent")
            XCTAssertTrue(app.buttons["saveEvent"].waitForNonExistence(timeout: 3))

            tap(app, "timeline.plan-p-n3")
            XCTAssertTrue(el(app, "card.planned").waitForExistence(timeout: 5))
            shot(app, "iphone-day-next-nap-card")
            closeCard(app)

            tap(app, "timeline.plan-p-bed")
            XCTAssertTrue(el(app, "card.planned").waitForExistence(timeout: 5))
            shot(app, "iphone-day-bedtime-card")
            closeCard(app)

            tap(app, "timeline.predicted-feed-1")
            XCTAssertTrue(el(app, "card.predicted").waitForExistence(timeout: 5))
            shot(app, "iphone-day-bottle-card")
            tap(app, "predictedFeed.log")
            XCTAssertTrue(el(app, "card.feed").waitForExistence(timeout: 5))
            shot(app, "iphone-day-bottle-log-feeding")
            app.terminate()

            // 2. iPhone night + overdue dream feed: row with Skip, Asleep now -> editor, night feed -> card
            app = launchApp(now: "2026-12-08T04:10",
                            extra: ["LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1", "LULL_BOTTLE_HISTORY": "3", "LULL_SCREENSHOT": "1"])
            swipeToTimeline(app)
            XCTAssertTrue(app.buttons["timeline.skipDreamFeed"].waitForExistence(timeout: 5))
            shot(app, "iphone-overdue-dream-feed-row")

            tap(app, "timeline.now")
            XCTAssertTrue(app.buttons["saveEvent"].waitForExistence(timeout: 5))
            shot(app, "iphone-night-asleep-now-editor")
            tap(app, "closeEvent")
            XCTAssertTrue(app.buttons["saveEvent"].waitForNonExistence(timeout: 3))

            tap(app, "timeline.predicted-p-df")
            XCTAssertTrue(el(app, "card.predicted").waitForExistence(timeout: 5))
            shot(app, "iphone-night-feed-card")
            app.terminate()

            // 3. iPhone AX5: card opened from a Coming up row
            app = launchApp(extra: ["LULL_FEED_PREDICTIONS": "1", "LULL_BOTTLE_HISTORY": "3", "LULL_SCREENSHOT": "1"],
                            size: "UICTContentSizeCategoryAccessibilityXXXL")
            swipeToTimeline(app)
            let axNap = app.buttons["timeline.plan-p-n3"]
            for _ in 0..<4 where !(axNap.exists && axNap.isHittable) { el(app, "feedScroll").swipeUp() }
            XCTAssertTrue(axNap.waitForExistence(timeout: 5))
            axNap.tap()
            XCTAssertTrue(el(app, "card.planned").waitForExistence(timeout: 5))
            shot(app, "iphone-ax5-next-nap-card")
            app.terminate()
        }
    }
}
