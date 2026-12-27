import XCTest

/// The folded iPhone Duo's outer display has a system vertical bar: the tabs and the + live there, and the floating bar is gone. A regular
/// iPhone keeps the floating bar at the bottom. Run on the iPhone Duo simulator (folded) and on an ordinary iPhone.
final class VerticalBarUITests: XCTestCase {
    @MainActor func launch() throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "phones only")
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"]
        app.launch()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["logButton"].waitForExistence(timeout: 8))
        app.buttons["btn.asleep"].waitForSettledFrame()
        app.buttons["logButton"].waitForSettledFrame()
        return app
    }
    static let titles = ["home": "Home", "chat": "Chat", "history": "Log", "settings": "Settings"]
    /// A tab's button: our floating bar's (identified), or the system tab bar's in the vertical bar (found by its title, on screen).
    @MainActor func tab(_ app: XCUIApplication, _ t: String) -> XCUIElement {
        let own = app.buttons["tab.\(t)"]
        if own.exists { return own }
        // (the hidden keyboard-shortcut buttons have "shortcut." identifiers, so only the system bar's are unidentified)
        return app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == ''", Self.titles[t]!)).firstMatch
    }
    /// Whether this simulator has the strip: the clock and the bar at the right edge (the folded Duo's outer display is narrow and tall).
    @MainActor func hasStrip(_ app: XCUIApplication) -> Bool { tab(app, "home").frame.minX > app.frame.width * 0.8 }
    /// Whether the custom floating bottom tab bar (`TabBarView`) is showing at the bottom of the screen.
    /// `VerticalBarTabs` reuses `"tab.home"` in the right-edge strip (`minX > 0.8 * width`), so presence alone cannot distinguish them.
    @MainActor func hasBottomTabBar(_ app: XCUIApplication) -> Bool {
        let win = app.frame
        return app.buttons.matching(identifier: "tab.home").allElementsBoundByIndex.contains {
            $0.exists && !$0.frame.isEmpty && $0.frame.minX < win.width * 0.8 && $0.frame.maxY > win.height * 0.85
        }
    }

    @MainActor func testTheTabsAreInTheVerticalBarOnTheFoldedDuoAndAtTheBottomElsewhere() throws {
        let app = try launch()
        let home = tab(app, "home"), plus = app.buttons["logButton"]
        XCTAssertTrue(plus.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "logButton").count, 1, "one +, not one per tab")
        if hasStrip(app) {
            // the strip: tabs stacked at the right edge, the + above them, nothing floating at the bottom
            for id in ["chat", "history", "settings"] {
                XCTAssertTrue(tab(app, id).exists, id)
                XCTAssertGreaterThan(tab(app, id).frame.minX, app.frame.width * 0.8, "\(id) is in the strip")
            }
            XCTAssertGreaterThan(tab(app, "chat").frame.minY, home.frame.minY, "stacked downward")
            // the Today feed page is off screen at the right, not peeking in beside the strip
            let feed = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'timeline.'")).firstMatch
            if feed.exists { XCTAssertGreaterThanOrEqual(feed.frame.minX, app.frame.width, "no peek of the feed page") }
            XCTAssertGreaterThan(plus.frame.minX, app.frame.width * 0.8, "the + is in the strip too")
            // Home has the full height: the buttons sit near the bottom of the screen
            XCTAssertGreaterThan(app.buttons["btn.asleep"].frame.maxY, app.frame.height * 0.85)
        } else {
            XCTAssertGreaterThan(home.frame.minY, app.frame.height * 0.8, "the floating bar at the bottom")
        }
    }

    @MainActor func testEveryTabOpensFromTheBarAndThePlusOpensTheLogSheet() throws {
        let app = try launch()
        // Settings' probe is its first section: Model & key is below the fold since #197
        for (id, probe) in [("chat", "chatInput"), ("history", "dayTitle"), ("settings", "addBaby")] {
            tab(app, id).tap()
            let found = app.descendants(matching: .any)[probe].firstMatch.waitForExistence(timeout: 8)
            XCTAssertTrue(found, "\(id) shows its page")
        }
        tab(app, "home").tap()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 8), "back on Home")
        app.buttons["logButton"].tap()
        XCTAssertTrue(app.buttons["tile.diaper"].waitForExistence(timeout: 8), "the + opens the Log sheet")
    }

    /// In the strip layout Log and Settings keep their top areas: the baby chip and "History", and the large "Settings" title.
    @MainActor func testLogAndSettingsKeepTheirTopAreasInTheStripLayout() throws {
        let app = try launch()
        tab(app, "history").tap()
        XCTAssertTrue(app.staticTexts["History"].waitForExistence(timeout: 8), "the History title")
        XCTAssertTrue(app.buttons["babyChip"].exists, "and the baby chip")
        tab(app, "settings").tap()
        XCTAssertTrue(app.staticTexts["Settings"].waitForExistence(timeout: 8), "the large Settings title")
    }

    /// LUL-30: every + the system's vertical bar holds, on screen: our + buttons ("logButton", or "logButton.<tab>" for a hidden tab's),
    /// not the History tab (it is labelled "Log" but has no identifier).
    @MainActor func plusButtons(_ app: XCUIApplication) -> [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logButton'")).allElementsBoundByIndex
            .filter { $0.exists && !$0.frame.isEmpty && app.frame.intersects($0.frame) }
    }
    @MainActor func assertOnePlus(_ app: XCUIApplication, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let plus = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logButton'")).firstMatch
        _ = plus.waitForExistence(timeout: 2)
        plus.waitForSettledFrame(interval: 0.15, timeout: 2)
        let found = plusButtons(app)
        XCTAssertEqual(found.count, 1, "exactly one + after \(when): \(found.map { "\($0.identifier)@\($0.frame)" })", file: file, line: line)
    }

    /// LUL-30: the vertical bar never accumulates a second +, whatever the tab switches, Home page swipes or log sheet dismissals before.
    @MainActor func testTheVerticalBarKeepsExactlyOnePlus() throws {
        let app = try launch()
        assertOnePlus(app, "launch")
        // one round of every switch (LUL-62 P9: it was two; the repeat was a LUL-30 stress loop, LayoutModeTests covers the tabs' rule)
        for id in ["history", "settings", "chat", "home", "settings", "history", "home"] { tab(app, id).tap(); assertOnePlus(app, "switching to \(id)") }
        // rapid switching, no settling
        for id in ["history", "settings", "home", "chat", "settings", "home"] { tab(app, id).tap() }
        assertOnePlus(app, "rapid switching")
        // Home's pages (Stats at the left)
        let page = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.15))
        let far = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.15))
        page.press(forDuration: 0.05, thenDragTo: far); assertOnePlus(app, "paging right")
        far.press(forDuration: 0.05, thenDragTo: page); assertOnePlus(app, "paging back")
        page.press(forDuration: 0.05, thenDragTo: far); page.press(forDuration: 0.05, thenDragTo: far); assertOnePlus(app, "paging right twice")
        far.press(forDuration: 0.05, thenDragTo: page); far.press(forDuration: 0.05, thenDragTo: page); assertOnePlus(app, "paging left twice")
        // the log sheet, dismissed, then with a tab switch right after
        openAndDismissLogSheet(app, whileUp: { if hasStrip(app) { assertOnePlus(app, "the log sheet is up") } })
        assertOnePlus(app, "dismissing the log sheet")
        for id in ["history", "settings", "home"] {
            openAndDismissLogSheet(app)
            tab(app, id).tap(); assertOnePlus(app, "log sheet then \(id)")
        }
    }

    /// Opens the + Log sheet and dismisses it by swiping it down, confirming it is gone.
    @MainActor func openAndDismissLogSheet(_ app: XCUIApplication, whileUp: () -> Void = {}, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons["logButton"].tap()
        let tile = app.buttons["tile.diaper"]
        XCTAssertTrue(tile.waitForExistence(timeout: 8), "the + opens the Log sheet", file: file, line: line)
        whileUp()
        func gone(_ t: TimeInterval) -> Bool {
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: tile)], timeout: t) == .completed
        }
        // the sheet's own top (its grabber area), then a tap outside it as the fallback
        let menu = app.descendants(matching: .any)["logMenu"].firstMatch
        (menu.exists ? menu : tile).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        if !gone(3) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.02)).tap() }
        XCTAssertTrue(gone(5), "the Log sheet is dismissed", file: file, line: line)
    }

    /// LUL-30: folding and unfolding the Duo changes the layout (four tabs, five tabs) and builds the bar's pages again; a rotation stands in
    /// for it on the simulator. Whatever the layout, the bar holds one + each time.
    @MainActor func testTheVerticalBarKeepsExactlyOnePlusWhenTheLayoutChanges() throws {
        let app = try launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        // one round: landscape, a tab, portrait, Home (LUL-62 P9: it was three; LayoutModeTests covers the layout rule)
        XCUIDevice.shared.orientation = .landscapeLeft
        app.windows.firstMatch.waitForSettledFrame(interval: 0.2, timeout: 3)
        assertOnePlus(app, "rotating to landscape")
        tab(app, "history").tap(); assertOnePlus(app, "a tab in landscape")
        XCUIDevice.shared.orientation = .portrait
        app.windows.firstMatch.waitForSettledFrame(interval: 0.2, timeout: 3)
        assertOnePlus(app, "rotating back to portrait")
        tab(app, "home").tap(); assertOnePlus(app, "Home again")
    }

    /// LUL-144: switching away to another app (so iOS runs its background snapshot cycle) and returning to Lull keeps the Home ring's
    /// settled frame and stays on whichever Home page was shown (Ring, Stats, or Feed).
    @MainActor func testHomeRingAndPageSurviveAppSwitchOnPhone() throws {
        let app = try launch()
        func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func waitForLabel(_ e: XCUIElement, _ label: String, timeout: TimeInterval = 5) -> Bool {
            let p = NSPredicate(format: "label == %@", label)
            return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: timeout) == .completed
        }
        // drag inside the content area (left of the folded Duo's right-edge vertical bar and clear of the left edge)
        func swipePager(right: Bool) {
            let win = app.windows.firstMatch
            let left = win.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.45))
            let midRight = win.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.45))
            if right { left.press(forDuration: 0.05, thenDragTo: midRight) }
            else { midRight.press(forDuration: 0.05, thenDragTo: left) }
        }
        let preferences = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        func switchToPreferencesAndBack(_ reason: String) {
            preferences.activate()
            XCTAssertTrue(preferences.wait(for: .runningForeground, timeout: 10), "\(reason): Preferences foregrounded")
            Thread.sleep(forTimeInterval: 1.5)   // allow iOS to run the background snapshot resize cycle
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "\(reason): Lull foregrounded")
            Thread.sleep(forTimeInterval: 0.5)   // let resume settle
        }

        let scroll = el("homeScroll"), ring = el("dayRing"), dots = el("pageDots")
        XCTAssertTrue(scroll.waitForExistence(timeout: 10), "homeScroll present on launch")
        XCTAssertTrue(ring.waitForExistence(timeout: 10), "dayRing present on launch")
        XCTAssertTrue(dots.waitForExistence(timeout: 5), "pageDots present on launch")
        XCTAssertTrue(waitForLabel(dots, "Page 2 of 3, the ring"), "Home opens on the ring: \(dots.label)")

        let initialRing = ring.frame
        let initialScroll = scroll.frame
        XCTAssertFalse(initialRing.isEmpty, "initial ring frame is non-empty")
        XCTAssertFalse(initialScroll.isEmpty, "initial homeScroll frame is non-empty")

        // 3x app-switch cycles on the Ring page
        for cycle in 1...3 {
            switchToPreferencesAndBack("ring cycle \(cycle)")
            XCTAssertTrue(scroll.waitForExistence(timeout: 5), "cycle \(cycle): homeScroll present")
            XCTAssertTrue(ring.waitForExistence(timeout: 5), "cycle \(cycle): dayRing present")
            XCTAssertTrue(waitForLabel(dots, "Page 2 of 3, the ring"), "cycle \(cycle): stayed on the ring (\(dots.label))")
            let resumedRing = ring.frame
            let resumedScroll = scroll.frame
            XCTAssertEqual(resumedRing.minX, initialRing.minX, accuracy: 2, "cycle \(cycle): ring minX")
            XCTAssertEqual(resumedRing.minY, initialRing.minY, accuracy: 2, "cycle \(cycle): ring minY")
            XCTAssertEqual(resumedRing.width, initialRing.width, accuracy: 2, "cycle \(cycle): ring width")
            XCTAssertEqual(resumedRing.height, initialRing.height, accuracy: 2, "cycle \(cycle): ring height")
            XCTAssertEqual(resumedScroll.minX, initialScroll.minX, accuracy: 2, "cycle \(cycle): homeScroll minX")
            XCTAssertEqual(resumedScroll.minY, initialScroll.minY, accuracy: 2, "cycle \(cycle): homeScroll minY")
            XCTAssertEqual(resumedScroll.width, initialScroll.width, accuracy: 2, "cycle \(cycle): homeScroll width")
            XCTAssertEqual(resumedScroll.height, initialScroll.height, accuracy: 2, "cycle \(cycle): homeScroll height")
        }

        // Stats page: swipe right from Ring, switch to Preferences & back, confirm Stats stays shown
        swipePager(right: true)
        XCTAssertTrue(waitForLabel(dots, "Page 1 of 3, stats"), "swiped to Stats: \(dots.label)")
        let statsWeek = app.buttons["stats.range.week"]
        XCTAssertTrue(statsWeek.waitForExistence(timeout: 5) && statsWeek.isHittable, "Stats content visible before switch")
        switchToPreferencesAndBack("stats page")
        XCTAssertTrue(dots.waitForExistence(timeout: 5), "pageDots present after returning to Stats")
        XCTAssertTrue(waitForLabel(dots, "Page 1 of 3, stats"), "stayed on Stats after app switch: \(dots.label)")
        XCTAssertTrue(statsWeek.waitForExistence(timeout: 5) && statsWeek.isHittable, "Stats content still visible after switch")

        // Feed page: swipe left twice from Stats, switch to Preferences & back, confirm Feed stays shown
        swipePager(right: false)
        XCTAssertTrue(waitForLabel(dots, "Page 2 of 3, the ring"), "swiped back to Ring: \(dots.label)")
        swipePager(right: false)
        XCTAssertTrue(waitForLabel(dots, "Page 3 of 3, today's feed"), "swiped to Feed: \(dots.label)")
        let feed = el("feedScroll"), timeline = el("todayTimeline")
        XCTAssertTrue(feed.waitForExistence(timeout: 5) && feed.isHittable, "Feed scroll visible before switch")
        XCTAssertTrue(timeline.waitForExistence(timeout: 5), "Today timeline visible before switch")
        switchToPreferencesAndBack("feed page")
        XCTAssertTrue(dots.waitForExistence(timeout: 5), "pageDots present after returning to Feed")
        XCTAssertTrue(waitForLabel(dots, "Page 3 of 3, today's feed"), "stayed on Feed after app switch: \(dots.label)")
        XCTAssertTrue(feed.waitForExistence(timeout: 5) && feed.isHittable, "Feed scroll still visible after switch")
        XCTAssertTrue(timeline.waitForExistence(timeout: 5), "Today timeline still visible after switch")
    }

    /// LUL-148: cold launch on the folded iPhone Duo (with animations ON) must reveal Home once in its settled vertical-bar layout
    /// with no bottom tab bar flash, no horizontal pager wipe, and no dayRing frame shift from first appearance to 1 s later.
    @MainActor func testColdLaunchOnDuoPreservesRingFrameFromFirstAppearance() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "phones only")
        let env = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:40"]

        // Warm up once (under LULL_MOCK=1 SwiftData is in-memory; this warms simulator/dyld caches and detects whether this simulator
        // hosts the folded Duo vertical bar strip).
        let warm = XCUIApplication()
        warm.launchEnvironment = env
        warm.launch()
        XCTAssertTrue(warm.buttons["btn.asleep"].waitForExistence(timeout: 20), "warm-up launch reached Home")
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "warm-up vertical bar settle")], timeout: 1.5)
        let isDuoStrip = hasStrip(warm)
        warm.terminate()

        // Cold relaunch with animations ON: capture dayRing's frame at its very first appearance.
        let app = XCUIApplication()
        app.launchEnvironment = env
        app.launch()

        let ring = app.descendants(matching: .any)["dayRing"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 20), "dayRing appeared on cold launch")
        let firstRing = ring.frame
        XCTAssertFalse(firstRing.isEmpty, "first dayRing frame is non-empty: \(firstRing)")

        if isDuoStrip {
            XCTAssertFalse(hasBottomTabBar(app), "no bottom tab bar at first appearance on folded Duo")
            let stripHome = tab(app, "home")
            XCTAssertTrue(stripHome.waitForExistence(timeout: 2), "vertical bar Home tab active at first appearance")
            XCTAssertGreaterThan(stripHome.frame.minX, app.frame.width * 0.8, "Home tab sits in the right-edge vertical bar at first appearance")
        }

        // Wait 1.0 s for any delayed vertical-bar swap, horizontal pager wipe, or ring-fit shift to finish, then compare frames.
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "post-launch settle")], timeout: 1.0)

        XCTAssertTrue(ring.exists, "dayRing stayed mounted after cold launch")
        let settledRing = ring.frame
        XCTAssertEqual(firstRing.minX, settledRing.minX, accuracy: 1.5, "cold-launch dayRing minX shifted: \(firstRing) -> \(settledRing)")
        XCTAssertEqual(firstRing.minY, settledRing.minY, accuracy: 1.5, "cold-launch dayRing minY shifted: \(firstRing) -> \(settledRing)")
        XCTAssertEqual(firstRing.width, settledRing.width, accuracy: 1.5, "cold-launch dayRing width shifted: \(firstRing) -> \(settledRing)")
        XCTAssertEqual(firstRing.height, settledRing.height, accuracy: 1.5, "cold-launch dayRing height shifted: \(firstRing) -> \(settledRing)")

        if isDuoStrip {
            XCTAssertFalse(hasBottomTabBar(app), "no bottom tab bar after settle on folded Duo")
            XCTAssertTrue(hasStrip(app), "vertical bar active after settle on folded Duo")
        }
    }

    /// LUL-186 (the duo-27.3 row): on the folded Duo's feed page (and on an ordinary iPhone) the Woke up row opens the Woke up card;
    /// Save moves the wake-up 10 minutes earlier at once, with Undo.
    @MainActor func testTheWokeUpRowOpensTheWokeUpCardAndSaveMovesTheWakeUp() throws {
        let app = try launch()
        app.swipeLeft()
        let wake = app.buttons["timeline.wake"]
        XCTAssertTrue(wake.waitForExistence(timeout: 8), "the Woke up row is a button")
        let feed = app.descendants(matching: .any)["feedScroll"].firstMatch
        for _ in 0..<6 where !wake.isHittable { feed.swipeUp() }
        XCTAssertTrue(wake.isHittable, "the Woke up row is on screen")
        XCTAssertEqual(wake.label, "Woke up, 6:50 AM")
        wake.tap()
        let card = app.descendants(matching: .any)["card.wakeUp"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "the Woke up card opens")
        if hasStrip(app) { XCTAssertLessThan(card.frame.minX, app.frame.width * 0.8, "the card is beside the strip, not under it") }
        app.buttons["wakeUp.minus5"].tap(); app.buttons["wakeUp.minus5"].tap()
        XCTAssertEqual(app.buttons["wakeUp.save"].label, "Save · 6:40 AM")
        app.buttons["wakeUp.save"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "Save closes the card")
        XCTAssertTrue(app.waitUntil(timeout: 5) { wake.exists && wake.label == "Woke up, 6:40 AM" }, wake.label)
        XCTAssertTrue(app.buttons["undo"].waitForExistence(timeout: 3), "Undo")
    }

    /// Screenshots (LULL_SHOT_DIR, LULL_SHOT_TAG); skipped otherwise.
    @MainActor func testShots() throws {
        let env = ProcessInfo.processInfo.environment
        let shotDir = env["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        let tag = env["LULL_SHOT_TAG"] ?? "bar"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let app = try launch()
        func shot(_ n: String) { sleep(1); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(n).png")) }
        shot("1-home")
        for (id, n) in [("chat", "2-chat"), ("history", "3-history"), ("settings", "4-settings")] { tab(app, id).tap(); sleep(1); shot(n) }
        tab(app, "home").tap(); sleep(1)
        app.buttons["logButton"].tap(); sleep(2); shot("5-plus")
    }
}
