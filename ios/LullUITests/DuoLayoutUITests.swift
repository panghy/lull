import XCTest

/// The layout beside the rail (the unfolded iPhone Duo and windows like it). The Duo's simulator runtime (27.1) is not installed on this
/// Mac, so these run on an iPad simulator with LULL_WINDOW making the app lay out in a window of the Duo's size, centred on the screen.
final class DuoLayoutUITests: XCTestCase {
    @MainActor func launch(_ window: String, landscape: Bool = false, extra: [String: String] = [:]) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad simulator only (a window stands in for the Duo)")
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_WINDOW": window].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    /// The window's frame on the screen: the rail's left edge and the content's right edge.
    @MainActor func windowFrame(_ app: XCUIApplication, width: Double, height: Double) -> CGRect {
        let s = app.windows.firstMatch.frame
        return CGRect(x: (s.width - width) / 2, y: (s.height - height) / 2, width: width, height: height)
    }

    // MARK: Portrait: 669 x 951

    @MainActor func testPortraitHasTheRailAndOneHomeColumnWithNoPaging() throws {
        let app = try launch("669x951")
        let w = windowFrame(app, width: 669, height: 951)
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 10), "the rail")
        XCTAssertEqual(app.buttons["tab.home"].frame.minX, w.minX, accuracy: 40, "at the window's left edge")
        XCTAssertFalse(el(app, "pageDots").exists, "no page dots: Home does not page")
        let ring = el(app, "dayRing")
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(ring.frame.minX, app.buttons["tab.home"].frame.maxX - 1, "the ring is beside the rail")
        XCTAssertLessThanOrEqual(ring.frame.maxX, w.maxX + 1, "and inside the window")
        // the buttons are under the ring in the same column, and the day's feed under them (scrolling), not on a page to the right
        let asleep = el(app, "btn.asleep")
        XCTAssertTrue(asleep.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(asleep.frame.minY, ring.frame.midY, "under the ring")
        XCTAssertLessThanOrEqual(asleep.frame.maxX, w.maxX + 1)
        let scroll = el(app, "homeScroll")
        for _ in 0..<6 where !el(app, "todayTimeline").isHittable { scroll.swipeUp() }
        XCTAssertTrue(el(app, "todayTimeline").exists, "the feed is below, in the same column")
        XCTAssertLessThanOrEqual(el(app, "todayTimeline").frame.maxX, w.maxX + 1)
    }

    /// With no zone bar, the ring is centred between the top of the scroll (under the chip) and the status card, the status card and the
    /// buttons end the first screenful, and the feed is still below.
    @MainActor func testPortraitCentresTheRingBetweenTheChipAndTheStatusCard() throws {
        let app = try launch("669x951")
        let ring = el(app, "dayRing"), status = el(app, "statusText"), scroll = el(app, "homeScroll")
        XCTAssertTrue(ring.waitForExistence(timeout: 10)); XCTAssertTrue(status.waitForExistence(timeout: 5)); sleep(1)
        let above = ring.frame.minY - scroll.frame.minY, below = status.frame.minY - ring.frame.maxY
        print("DUO centre: scroll \(scroll.frame) ring \(ring.frame) status \(status.frame) above \(above) below \(below)")
        XCTAssertGreaterThan(above, 20, "room above the ring")
        XCTAssertGreaterThan(below, 20, "room below the ring")
        XCTAssertLessThanOrEqual(abs(above - below), 30, "centred: \(above) above, \(below) below")
        let asleep = el(app, "btn.asleep")
        XCTAssertLessThanOrEqual(asleep.frame.maxY, scroll.frame.maxY + 1, "the buttons are on the first screenful")
        for _ in 0..<6 where !el(app, "todayTimeline").isHittable { scroll.swipeUp() }
        XCTAssertTrue(el(app, "todayTimeline").isHittable, "the feed is still below")
    }

    /// The left and right ends of what a tab shows: its texts, fields, buttons and switches, leaving out the rail itself.
    @MainActor func contentBounds(_ app: XCUIApplication, railRight: CGFloat) -> (left: CGFloat, right: CGFloat) {
        var left = CGFloat.infinity, right = -CGFloat.infinity
        for type in [XCUIElement.ElementType.staticText, .textField, .button, .switch, .image] {
            for e in app.descendants(matching: type).allElementsBoundByIndex where e.exists && !e.frame.isEmpty && e.isHittable {
                let id = e.identifier
                if id.hasPrefix("tab.") || id == "logButton" || e.frame.maxX <= railRight + 1 { continue }   // the rail itself
                left = min(left, e.frame.minX); right = max(right, e.frame.maxX)
            }
        }
        return (left, right)
    }

    @MainActor func testEveryTabFillsTheSameContentAreaBesideTheRail() throws {
        let app = try launch("669x951")
        let w = windowFrame(app, width: 669, height: 951)
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 10))
        let railRight = app.buttons["tab.home"].frame.maxX
        var frames: [String: CGRect] = [:], bounds: [String: (CGFloat, CGFloat)] = [:]
        XCTAssertTrue(el(app, "homeScroll").waitForExistence(timeout: 8))
        frames["home"] = el(app, "homeScroll").frame; bounds["home"] = contentBounds(app, railRight: railRight)
        app.buttons["tab.chat"].tap(); XCTAssertTrue(el(app, "chatScroll").waitForExistence(timeout: 8)); sleep(1)
        frames["chat"] = el(app, "chatScroll").frame; bounds["chat"] = contentBounds(app, railRight: railRight)
        app.buttons["tab.history"].tap(); XCTAssertTrue(el(app, "logList").waitForExistence(timeout: 8)); sleep(1)
        frames["history"] = el(app, "logList").frame; bounds["history"] = contentBounds(app, railRight: railRight)
        app.buttons["tab.settings"].tap(); XCTAssertTrue(el(app, "settingsForm").waitForExistence(timeout: 8)); sleep(1)
        frames["settings"] = el(app, "settingsForm").frame; bounds["settings"] = contentBounds(app, railRight: railRight)
        // every tab's page is the same size and place
        let rights = frames.values.map(\.maxX)
        XCTAssertLessThanOrEqual((rights.max() ?? 0) - (rights.min() ?? 0), 2, "the same right edge on every tab: \(frames)")
        // what each shows starts at about the same place beside the rail (a page's own padding differs by a few points)
        let contentLefts = bounds.values.map(\.0)
        XCTAssertLessThanOrEqual((contentLefts.max() ?? 0) - (contentLefts.min() ?? 0), 40, "about the same left edge on every tab: \(bounds)")
        // and what each shows stays beside the rail and inside the window, out to near the right edge (no 680 or 760 column)
        for (tab, b) in bounds {
            XCTAssertGreaterThanOrEqual(b.0, railRight - 1, "\(tab): content starts beside the rail, not under it (\(b), rail right \(railRight))")
            XCTAssertLessThanOrEqual(b.1, w.maxX + 1, "\(tab): inside the window")
            XCTAssertGreaterThanOrEqual(b.1, w.maxX - 48, "\(tab): fills the content area to its right edge (\(b))")
        }
    }

    // MARK: Landscape: 951 x 669

    @MainActor func testLandscapeShowsTheRingAndATwoPaneRightColumn() throws {
        let app = try launch("951x669", landscape: true)
        let w = windowFrame(app, width: 951, height: 669)
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 10))
        let ring = el(app, "dayRing"), asleep = el(app, "btn.asleep")
        XCTAssertTrue(ring.waitForExistence(timeout: 8)); XCTAssertTrue(asleep.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(asleep.frame.minX, ring.frame.maxX - 40, "the buttons are in the right pane, beside the ring")
        XCTAssertLessThanOrEqual(asleep.frame.maxX, w.maxX + 1)
        XCTAssertFalse(el(app, "pageDots").exists)
        // the right pane is 340 wide: the two buttons share it
        let right = max(asleep.frame.maxX, el(app, "btn.feeding").frame.maxX), left = min(asleep.frame.minX, el(app, "btn.feeding").frame.minX)
        XCTAssertEqual(right - left, 340, accuracy: 30, "a 340 pt pane")
        app.buttons["tab.settings"].tap()
        XCTAssertTrue(el(app, "settingsPart.babies").waitForExistence(timeout: 8), "Settings: the sections list beside the detail")
    }

    // MARK: TF31 round 2: Settings' split and the baby's chip beside the rail

    /// Landscape Settings: the sections list starts beside the rail (no second 92 pt gutter), its heading and the detail's on one line, and
    /// the day boundary ("Midnight to midnight") on one line.
    @MainActor func testLandscapeSettingsSplitSitsBesideTheRailWithItsHeadingsOnOneLine() throws {
        let app = try launch("951x669", landscape: true)
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["tab.settings"].waitForExistence(timeout: 10))
        let railRight = app.buttons["tab.home"].frame.maxX
        app.buttons["tab.settings"].tap()
        let babies = el(app, "settingsPart.babies"), heading = el(app, "settingsHeading"), detail = el(app, "settingsDetailHeading")
        XCTAssertTrue(babies.waitForExistence(timeout: 8)); XCTAssertTrue(heading.waitForExistence(timeout: 5)); XCTAssertTrue(detail.waitForExistence(timeout: 5))
        sleep(1)
        print("DUO settings: rail \(railRight) heading \(heading.frame) detail \(detail.frame) babies \(babies.frame)")
        XCTAssertLessThan(babies.frame.minX - railRight, 48, "the sections list is beside the rail, not 92 pt further in")
        XCTAssertLessThan(heading.frame.minX - railRight, 48, "and so is its heading")
        XCTAssertEqual(heading.frame.minY, detail.frame.minY, accuracy: 1, "the two headings on one line")
        let boundary = el(app, "stats.boundary")
        for _ in 0..<4 where !boundary.isHittable { el(app, "settingsForm").swipeUp() }
        XCTAssertTrue(boundary.exists)
        XCTAssertLessThan(boundary.frame.height, 44, "\"Midnight to midnight\" on one line (\(boundary.frame))")
    }

    /// Home and Stats beside the rail: the baby's chip is at exactly the same place on both, in landscape and in portrait.
    /// The chip on screen (a tab kept alive behind the one shown has its own, not hittable).
    @MainActor func shownChip(_ app: XCUIApplication) -> XCUIElement? {
        app.buttons.matching(identifier: "babyChip").allElementsBoundByIndex.first { $0.exists && $0.isHittable }
    }

    @MainActor func testTheBabyChipDoesNotMoveBetweenHomeAndStats() throws {
        for (window, landscape) in [("951x669", true), ("669x951", false)] {
            let app = try launch(window, landscape: landscape)
            let chip = app.buttons["babyChip"]
            XCTAssertTrue(chip.waitForExistence(timeout: 10), window)
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 8)); sleep(1)
            let home = try XCTUnwrap(shownChip(app), window).frame
            app.buttons["tab.stats"].tap()
            XCTAssertTrue(el(app, "statsView").waitForExistence(timeout: 8), window); sleep(1)
            let stats = try XCTUnwrap(shownChip(app), "\(window): a chip on Stats").frame
            print("DUO chip \(window): home \(home) stats \(stats)")
            XCTAssertEqual(stats.minX, home.minX, accuracy: 0.5, "\(window): the same x")
            XCTAssertEqual(stats.minY, home.minY, accuracy: 0.5, "\(window): the same y")
            // pinned: it stays put while the page scrolls
            el(app, "statsView").swipeUp(); sleep(1)
            XCTAssertEqual(try XCTUnwrap(shownChip(app)).frame.minY, home.minY, accuracy: 0.5, "\(window): pinned above the scroll")
            app.terminate()
        }
    }

    // MARK: Folded: 466

    @MainActor func testTheFoldedScreenIsTheIPhoneLayout() throws {
        let app = try launch("466x1000")
        XCTAssertTrue(el(app, "btn.asleep").waitForExistence(timeout: 10))
        XCTAssertTrue(el(app, "pageDots").waitForExistence(timeout: 5), "the iPhone's two pages")
        XCTAssertTrue(el(app, "logButton").exists, "with the floating bar")
    }

    // MARK: The pages do not peek

    /// A safe area on one side only (a notch, a hinge) used to push the second page into view at the screen's edge.
    @MainActor func testTheNextHomePageDoesNotPeekWhenTheSafeAreaIsOnOneSide() throws {
        for window in ["528x1000"] {   // less the 62 pt safe area: the iPhone layout (466); the wider windows use the rail and do not page
            let app = try launch(window, extra: ["LULL_SAFE_LEADING": "62"])
            let w = windowFrame(app, width: Double(window.split(separator: "x")[0])!, height: 1000)
                        XCTAssertTrue(el(app, "pageDots").waitForExistence(timeout: 10), "\(window) pages")
            let feed = el(app, "feedScroll")
            XCTAssertTrue(feed.waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(feed.frame.minX, w.maxX - 0.5, "\(window): the feed page starts at the window's right edge, none of it shows (minX \(feed.frame.minX), edge \(w.maxX))")
            app.terminate()
        }
    }

    /// The folded Duo's vertical bar takes the right edge: the feed page must not show at the right edge, and the sun stays left of the strip.
    @MainActor func testTheNextHomePageDoesNotPeekUnderATrailingStrip() throws {
        let window = "528x1000"
        let app = try launch(window, extra: ["LULL_SAFE_TRAILING": "100"])
        let w = windowFrame(app, width: 528, height: 1000)
        XCTAssertTrue(el(app, "pageDots").waitForExistence(timeout: 10))
        let feed = el(app, "feedScroll")
        XCTAssertTrue(feed.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(feed.frame.minX, w.maxX - 0.5, "the feed page starts at the window's right edge (minX \(feed.frame.minX), edge \(w.maxX))")
        let ring = el(app, "dayRing")
        XCTAssertLessThanOrEqual(ring.frame.maxX, w.maxX - 100 + 1, "the ring is left of the strip")
    }

    /// Screenshots for the pull request (LULL_SHOT_DIR=/path); skipped otherwise.
    @MainActor func testShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for (tag, window, landscape) in [("portrait", "669x951", false), ("landscape", "951x669", true), ("folded", "466x1000", false)] {
            let app = try launch(window, landscape: landscape)
            XCTAssertTrue(el(app, "btn.asleep").waitForExistence(timeout: 10))
            func shot(_ name: String) {
                sleep(1)
                // drawn through its UIImage, so a landscape screenshot is saved upright
                let image = XCUIScreen.main.screenshot().image
                let upright = UIGraphicsImageRenderer(size: image.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = image.scale; return f }())
                    .image { _ in image.draw(at: .zero) }
                try? upright.pngData()?.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(name).png"))
            }
            shot("1-home")
            for (id, name) in [("tab.stats", "1b-stats"), ("tab.chat", "2-chat"), ("tab.history", "3-history"), ("tab.settings", "4-settings")] where app.buttons[id].exists {
                app.buttons[id].tap(); sleep(1); shot(name)
            }
            app.terminate()
        }
    }

    /// Screenshots of a whole device (no window stand-in): the iPad full screen in both orientations, or the Duo simulator as it stands.
    /// LULL_SHOT_DIR=/path and LULL_SHOT_TAG=name; skipped otherwise.
    @MainActor func testDeviceShots() throws {
        let env = ProcessInfo.processInfo.environment
        let shotDir = env["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let tag0 = env["LULL_SHOT_TAG"] ?? "device"
        try FileManager.default.createDirectory(atPath: shotDir!, withIntermediateDirectories: true)
        for (o, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = o
            let app = XCUIApplication()
            app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_SEED_CHAT": env["LULL_SHOT_CHAT"] ?? ""]
            app.launch()
            XCTAssertTrue(el(app, "btn.asleep").waitForExistence(timeout: 12))
            sleep(3)   // the rotation has settled
            func shot(_ n: String) { sleep(2); try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shotDir!)/\(tag0)-\(name)-\(n).png")) }
            shot("1-home")
            for (id, n) in [("tab.chat", "2-chat"), ("tab.history", "3-history"), ("tab.settings", "4-settings")] {
                if app.buttons[id].waitForExistence(timeout: 3) { app.buttons[id].tap(); sleep(1); shot(n) }
            }
            app.terminate()
        }
    }
}
