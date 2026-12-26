import XCTest

/// The layout beside the rail (the unfolded iPhone Duo and windows like it). The Duo's simulator runtime (27.1) is not installed on this
/// Mac, so these run on an iPad simulator with LULL_WINDOW making the app lay out in a window of the Duo's size, centred on the screen.
final class DuoLayoutUITests: XCTestCase {
    /// Fallback screenshot if no explicit shot was taken, or the screen the test failed on (LUL-80).
    override func tearDown() {
        nonisolated(unsafe) let test = self   // tearDown runs on the main thread (assumeIsolated checks it); XCTestCase is not Sendable
        MainActor.assumeIsolated { test.keepLayoutShotUnlessSkipped() }
        super.tearDown()
    }

    @MainActor func launch(_ window: String, landscape: Bool = false, extra: [String: String] = [:]) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad simulator only (a window stands in for the Duo)")
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_WINDOW": window, "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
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
        keepLayoutShot("portrait home")
        let scroll = el(app, "homeScroll")
        for _ in 0..<6 where !el(app, "todayTimeline").isHittable { scroll.swipeUp() }
        XCTAssertTrue(el(app, "todayTimeline").exists, "the feed is below, in the same column")
        XCTAssertLessThanOrEqual(el(app, "todayTimeline").frame.maxX, w.maxX + 1)
        keepLayoutShot("portrait feed")
    }

    /// LUL-174: in portrait (669×951, visible ~860 pt >= 700), the ring anchors near the top bar (`tallTopPadding = 8 pt`),
    /// fills the column's width, and the status card sits directly underneath it with no dead gap, keeping the buttons on the
    /// first screenful and the day's feed below.
    @MainActor func testPortraitCentresTheRingBetweenTheChipAndTheStatusCard() throws {
        let app = try launch("669x951")
        let w = windowFrame(app, width: 669, height: 951)
        let ring = el(app, "dayRing"), status = el(app, "statusText"), scroll = el(app, "homeScroll")
        XCTAssertTrue(ring.waitForExistence(timeout: 10)); XCTAssertTrue(status.waitForExistence(timeout: 5))
        ring.waitForSettledFrame(); status.waitForSettledFrame()
        let above = ring.frame.minY - scroll.frame.minY, below = status.frame.minY - ring.frame.maxY
        print("DUO portrait: scroll \(scroll.frame) ring \(ring.frame) status \(status.frame) above \(above) below \(below)")
        XCTAssertGreaterThanOrEqual(above, 4, "anchored near the top bar (\(above) pt)")
        XCTAssertLessThanOrEqual(above, 24, "the ring rides high, anchored under the chip (\(above) pt)")
        XCTAssertLessThanOrEqual(below, 60, "LUL-174: no dead gap between the ring and the status card (\(below) pt)")
        // the ring fills the column beside the rail (the content less its 28 pt margins)
        let column = w.maxX - app.buttons["tab.home"].frame.maxX
        XCTAssertGreaterThanOrEqual(ring.frame.width, column - 2 * 28 - 30, "the ring is as wide as the column (\(ring.frame.width) of \(column))")
        let asleep = el(app, "btn.asleep")
        XCTAssertLessThanOrEqual(asleep.frame.maxY, scroll.frame.maxY + 1, "the buttons are on the first screenful")
        keepLayoutShot("portrait ring")
        for _ in 0..<6 where !el(app, "todayTimeline").isHittable { scroll.swipeUp() }
        XCTAssertTrue(el(app, "todayTimeline").isHittable, "the feed is still below")
        keepLayoutShot("portrait feed")
    }

    /// LUL-174: pulling down on `railColumnLayout`'s `homeScroll` invokes `store.pullToRefresh()` (clearing a stale plan).
    @MainActor func testPortraitPullToRefreshOnRailColumnRefreshesStalePlan() throws {
        let app = try launch("669x951", extra: ["LULL_STALE_PLAN": "1"])
        let retry = app.buttons["staleTryAgain"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15), "two failed pulls: staleLine is shown in railColumnLayout")
        let scroll = app.scrollViews["homeScroll"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5), "railColumnLayout homeScroll")
        scroll.waitForSettledFrame()
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
            .press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        let line = app.descendants(matching: .any)["staleLine"].firstMatch
        let deadline = Date().addingTimeInterval(15)
        while line.exists && Date() < deadline { usleep(50_000) }
        XCTAssertFalse(line.exists, "pulling down on railColumnLayout homeScroll must run store.pullToRefresh() and clear staleLine")
        keepLayoutShot("portrait pull to refresh")
    }

    /// LUL-2: in portrait (and in a Duo-size landscape window beside the rail) the rail's pill and the baby's chip start on one tight top
    /// baseline (16 pt down in a window with no safe area), and the + (its 64 pt glass circle) is as far from the left edge as from the
    /// bottom one (22 pt).
    @MainActor func testUnfoldedPortraitNavAndChipShareTightTopBaselineAndEquidistantPlus() throws {
        for (window, landscape, width, height) in [("669x951", false, 669.0, 951.0), ("951x669", true, 951.0, 669.0)] {
            let app = try launch(window, landscape: landscape)
            let w = windowFrame(app, width: width, height: height)
            let plus = el(app, "logButton"), home = app.buttons["tab.home"], chip = app.buttons["babyChip"].firstMatch
            XCTAssertTrue(plus.waitForExistence(timeout: 10), window); XCTAssertTrue(chip.waitForExistence(timeout: 10), window)
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 8))
            plus.waitForSettledFrame(); chip.waitForSettledFrame()
            let pillTop = home.frame.minY - 6   // the Home item sits 6 pt inside the pill
            let left = plus.frame.minX - w.minX, bottom = w.maxY - plus.frame.maxY
            print("DUO baseline \(window): pill top \(pillTop - w.minY) chip \(chip.frame.minY - w.minY) plus \(plus.frame) left \(left) bottom \(bottom)")
            XCTAssertEqual(pillTop, chip.frame.minY, accuracy: 2, "\(window): the pill and the chip on one baseline")
            XCTAssertEqual(chip.frame.minY - w.minY, 16, accuracy: 2, "\(window): 16 pt from the top, no doubled margin")
            XCTAssertEqual(home.frame.minX - 6 - w.minX, 16, accuracy: 2, "\(window): the pill 16 pt from the left")
            XCTAssertEqual(left, bottom, accuracy: 2, "\(window): the + as far from the left as from the bottom (\(left), \(bottom))")
            XCTAssertEqual(left, 22, accuracy: 2, window)
            keepLayoutShot("\(landscape ? "landscape" : "portrait") \(window)")
            app.terminate()
        }
    }

    /// LUL-2 (iOS 27.1 HIG): the unfolded Duo in landscape has the system's vertical bar at the right. The tabs (Stats too) and the + live
    /// there, there is no rail at the left, and Home has its two panes in the room left of the bar.
    @MainActor func testUnfoldedLandscapeUsesTheVerticalBarAndATwoPaneHome() throws {
        let app = try launch("951x669", landscape: true, extra: ["LULL_SAFE_TRAILING": "100", "LULL_VERTICAL_BAR_EDGE": "2"])
        let w = windowFrame(app, width: 951, height: 669)
        let ring = el(app, "dayRing"), asleep = el(app, "btn.asleep")
        XCTAssertTrue(ring.waitForExistence(timeout: 15)); XCTAssertTrue(asleep.waitForExistence(timeout: 8))
        ring.waitForSettledFrame(); asleep.waitForSettledFrame()
        // no rail: none of our rail's identified tab buttons is on screen at the left
        for t in ["home", "stats", "chat", "history", "settings"] {
            let own = app.buttons["tab.\(t)"]
            XCTAssertFalse(own.exists && own.isHittable && own.frame.minX < w.minX + 120, "no rail item \(t) at the left")
        }
        // the system's tab buttons for all five places, Stats among them (by title; the system may keep the tab's identifier), none at the
        // left edge, and the +
        for title in ["Home", "Stats", "Chat", "Log", "Settings"] {
            let tabs = app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'shortcut.')", title)).allElementsBoundByIndex
                .filter { $0.exists && !$0.frame.isEmpty }
            XCTAssertFalse(tabs.isEmpty, "\(title) in the system's bar")
            XCTAssertTrue(tabs.allSatisfy { $0.frame.minX >= w.minX + 120 || $0.frame.minY > w.maxY - 120 }, "\(title): not a rail at the left edge (\(tabs.map(\.frame)))")
        }
        XCTAssertTrue(el(app, "logButton").exists, "the + in the system's bar")
        // two panes: the ring at the left, the buttons in the right pane, all left of the 100 pt strip
        XCTAssertGreaterThan(asleep.frame.minX, ring.frame.maxX - 40, "the buttons in the right pane, beside the ring")
        XCTAssertLessThanOrEqual(asleep.frame.maxX, w.maxX - 100 + 1, "left of the strip")
        XCTAssertLessThan(ring.frame.minX - w.minX, 60, "the ring starts near the left edge: no rail")
        XCTAssertGreaterThanOrEqual(ring.frame.width, 400, "a big ring (\(ring.frame.width))")
        keepLayoutShot("landscape vertical bar home")
        // LUL-30: one + in the bar (not one per tab), after switching through all five tabs
        for (title, probe) in [("Settings", "settingsForm"), ("Log", "logList"), ("Stats", "statsView"), ("Chat", "chatScroll"), ("Home", "dayRing")] {
            let tab = try XCTUnwrap(app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'shortcut.' OR identifier BEGINSWITH 'logButton')", title)).allElementsBoundByIndex
                .first { $0.exists && !$0.frame.isEmpty }, "tab \(title) not found")
            tab.tap()
            XCTAssertTrue(el(app, probe).waitForExistence(timeout: 5), "tab \(title) opened")
            el(app, "logButton").waitForSettledFrame()
            let plus = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logButton'")).allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty }
            XCTAssertEqual(plus.count, 1, "one + in the bar after \(title): \(plus.map { "\($0.identifier)@\($0.frame)" })")
        }
    }

    /// PR review (LUL-2): the phone's bottom-right dock (a fallback for a phone landscape window with no vertical bar), forced here on the
    /// iPad (LULL_FORCE_PHONE_DOCK, debug and mock only) since a phone simulator cannot show a rail-wide window: its + opens the Log.
    @MainActor func testTheDockPlusOpensTheLog() throws {
        let app = try launch("951x669", landscape: true, extra: ["LULL_FORCE_PHONE_DOCK": "1"])
        let w = windowFrame(app, width: 951, height: 669)
        let plus = el(app, "logButton")
        XCTAssertTrue(plus.waitForExistence(timeout: 15)); plus.waitForSettledFrame()
        XCTAssertGreaterThan(plus.frame.minX, w.midX, "the + docks at the right")
        XCTAssertGreaterThan(plus.frame.minY, w.midY, "at the bottom")
        XCTAssertFalse(app.buttons["tab.home"].exists && app.buttons["tab.home"].frame.minX < w.minX + 60, "no rail at the left")
        keepLayoutShot("phone dock")
        plus.tap()
        XCTAssertTrue(el(app, "logMenu").waitForExistence(timeout: 5), "the + opens the Log")
        XCTAssertTrue(app.buttons["tile.diaper"].waitForExistence(timeout: 3), "with its tiles")
        keepLayoutShot("log menu")
    }

    /// The left and right ends of what a tab shows: its texts, fields, buttons and switches, leaving out the rail itself.
    /// One snapshot (LUL-62 P5 / LUL-182 A4): `isHittable` is asked only of the elements that could be the leftmost or the rightmost,
    /// in that order, using a resilient live-element resolver so SwiftUI List/Form/ScrollView index shifts do not trigger the
    /// element-by-element fallback while hidden/occluded elements from inactive tabs are still excluded by real `isHittable`.
    private func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.maxX - b.maxX) <= 1
            && abs(a.minY - b.minY) <= 1 && abs(a.maxY - b.maxY) <= 1
    }

    @MainActor private func resolveLiveElement(_ app: XCUIApplication, for c: ScannedElement) -> XCUIElement? {
        if let e = app.element(for: c) { return e }
        if !c.identifier.isEmpty {
            for e in app.descendants(matching: c.type).matching(identifier: c.identifier).allElementsBoundByIndex {
                guard e.exists else { continue }
                let f = e.frame
                if e.identifier == c.identifier && framesMatch(f, c.frame) { return e }
            }
        }
        if !c.label.isEmpty {
            for e in app.descendants(matching: c.type).matching(NSPredicate(format: "label == %@", c.label)).allElementsBoundByIndex {
                guard e.exists else { continue }
                let f = e.frame
                if e.identifier == c.identifier && framesMatch(f, c.frame) { return e }
            }
        }
        return nil
    }

    @MainActor func contentBounds(_ app: XCUIApplication, railRight: CGFloat, window: CGRect) -> (left: CGFloat, right: CGFloat) {
        guard let scanned = app.scan(contentTypes) else { return contentBoundsElementByElement(app, railRight: railRight) }
        let candidates = scanned.filter {
            !$0.frame.isEmpty
                && !($0.identifier.hasPrefix("tab.") || $0.identifier == "logButton" || $0.frame.maxX <= railRight + 1)
                && !($0.frame.maxY <= window.minY || $0.frame.minY >= window.maxY || $0.frame.minX >= window.maxX)
        }
        /// The first hittable one in that order; `stale` if an element cannot be resolved live (the screen changed since the scan).
        func first(_ sorted: [ScannedElement]) -> (frame: CGRect?, stale: Bool) {
            for c in sorted {
                guard let e = resolveLiveElement(app, for: c) else { return (nil, true) }
                if e.isHittable { return (e.frame, false) }
            }
            return (nil, false)
        }
        let l = first(candidates.sorted { $0.frame.minX < $1.frame.minX })
        let r = first(candidates.sorted { $0.frame.maxX > $1.frame.maxX })
        if l.stale || r.stale { return contentBoundsElementByElement(app, railRight: railRight) }
        return (l.frame?.minX ?? .infinity, r.frame?.maxX ?? -.infinity)
    }
    let contentTypes: [XCUIElement.ElementType] = [.staticText, .textField, .button, .switch, .image]

    @MainActor func contentBoundsElementByElement(_ app: XCUIApplication, railRight: CGFloat) -> (left: CGFloat, right: CGFloat) {
        var left = CGFloat.infinity, right = -CGFloat.infinity
        for type in contentTypes {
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
        frames["home"] = el(app, "homeScroll").frame; bounds["home"] = contentBounds(app, railRight: railRight, window: w)
        keepLayoutShot("portrait home")
        app.buttons["tab.chat"].tap(); XCTAssertTrue(el(app, "chatScroll").waitForExistence(timeout: 8)); el(app, "chatScroll").waitForSettledFrame()
        frames["chat"] = el(app, "chatScroll").frame; bounds["chat"] = contentBounds(app, railRight: railRight, window: w)
        keepLayoutShot("portrait chat")
        app.buttons["tab.history"].tap(); XCTAssertTrue(el(app, "logList").waitForExistence(timeout: 8)); el(app, "logList").waitForSettledFrame()
        frames["history"] = el(app, "logList").frame; bounds["history"] = contentBounds(app, railRight: railRight, window: w)
        keepLayoutShot("portrait history")
        app.buttons["tab.settings"].tap(); XCTAssertTrue(el(app, "settingsForm").waitForExistence(timeout: 8)); el(app, "settingsForm").waitForSettledFrame()
        frames["settings"] = el(app, "settingsForm").frame; bounds["settings"] = contentBounds(app, railRight: railRight, window: w)
        keepLayoutShot("portrait settings")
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
        // LUL-133: unfolded Duo keeps the pinned Now row without repeating the ring's live duration
        let nowRow = el(app, "timeline.now")
        XCTAssertTrue(nowRow.waitForExistence(timeout: 5), "the Now row in the right pane")
        XCTAssertTrue(nowRow.label.hasPrefix("Awake now, since "), nowRow.label)
        XCTAssertEqual(nowRow.label.components(separatedBy: ", ").count, 2, "LUL-133: unfolded Duo omits live duration from the Now row: \(nowRow.label)")
        XCTAssertFalse(nowRow.label.contains("minute") || nowRow.label.contains("hour"), "LUL-133: unfolded Duo omits live duration: \(nowRow.label)")
        keepLayoutShot("landscape home")
        app.buttons["tab.settings"].tap()
        XCTAssertTrue(el(app, "settingsPart.babies").waitForExistence(timeout: 8), "Settings: the sections list beside the detail")
        keepLayoutShot("landscape settings")
    }

    // MARK: TF31 round 2: Settings' split and the baby's chip beside the rail

    /// Landscape Settings: the sections list starts beside the rail (no second rail-wide gutter), its heading and the detail's on one line, and
    /// the day boundary ("Midnight to midnight") on one line.
    @MainActor func testLandscapeSettingsSplitSitsBesideTheRailWithItsHeadingsOnOneLine() throws {
        let app = try launch("951x669", landscape: true)
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["tab.settings"].waitForExistence(timeout: 10))
        let railRight = app.buttons["tab.home"].frame.maxX
        app.buttons["tab.settings"].tap()
        let babies = el(app, "settingsPart.babies"), heading = el(app, "settingsHeading"), detail = el(app, "settingsDetailHeading")
        XCTAssertTrue(babies.waitForExistence(timeout: 8)); XCTAssertTrue(heading.waitForExistence(timeout: 5)); XCTAssertTrue(detail.waitForExistence(timeout: 5))
        babies.waitForSettledFrame(); detail.waitForSettledFrame()
        print("DUO settings: rail \(railRight) heading \(heading.frame) detail \(detail.frame) babies \(babies.frame)")
        XCTAssertLessThan(babies.frame.minX - railRight, 48, "the sections list is beside the rail, not a rail's width further in")
        XCTAssertLessThan(heading.frame.minX - railRight, 48, "and so is its heading")
        XCTAssertEqual(heading.frame.minY, detail.frame.minY, accuracy: 1, "the two headings on one line")
        keepLayoutShot("landscape settings headings")
        let boundary = el(app, "stats.boundary")
        for _ in 0..<4 where !boundary.isHittable { el(app, "settingsForm").swipeUp() }
        XCTAssertTrue(boundary.exists)
        XCTAssertLessThan(boundary.frame.height, 44, "\"Midnight to midnight\" on one line (\(boundary.frame))")
        keepLayoutShot("landscape settings boundary")
    }

    /// LUL-17: the sections list's cards and the detail's cards do not touch across the hairline (rail stand-in and the vertical-bar Duo).
    @MainActor func testLandscapeSettingsSplitHasClearGutterBetweenColumns() throws { try assertSettingsGutter(extra: [:]) }
    @MainActor func testLandscapeSettingsSplitHasClearGutterWithTheVerticalBar() throws {
        try assertSettingsGutter(extra: ["LULL_SAFE_TRAILING": "100", "LULL_VERTICAL_BAR_EDGE": "2"])
    }
    /// Screenshots of the Settings split for the pull request (LULL_SHOT_DIR=/path); skipped otherwise.
    @MainActor func testSettingsSplitShots() throws {
        let dir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(dir == nil, "LULL_SHOT_DIR not set")
        let cases: [(String, String, [String: String])] = [("duo-rail-951x669", "951x669", [:]),
            ("duo-bar-951x669", "951x669", ["LULL_SAFE_TRAILING": "100", "LULL_VERTICAL_BAR_EDGE": "2"]), ("ipad11-1194x834", "1194x834", [:])]
        for (name, window, extra) in cases {
            let app = try launch(window, landscape: true, extra: extra)
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 20))
            let bar = app.buttons.matching(NSPredicate(format: "label == 'Settings' AND NOT (identifier BEGINSWITH 'shortcut.')")).allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty }
            (extra.isEmpty ? app.buttons["tab.settings"] : bar[0]).tap()
            XCTAssertTrue(el(app, "settingsPart.babies").waitForExistence(timeout: 8)); sleep(2)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir!)/settings-\(name).png"))
            app.terminate()
        }
    }
    @MainActor func assertSettingsGutter(extra: [String: String]) throws {
        do {
            let app = try launch("951x669", landscape: true, extra: extra)
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 20))
            let bar = app.buttons.matching(NSPredicate(format: "label == 'Settings' AND NOT (identifier BEGINSWITH 'shortcut.')")).allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty }
            (extra.isEmpty ? app.buttons["tab.settings"] : bar[0]).tap()
            let babies = el(app, "settingsPart.babies"), heading = el(app, "settingsHeading"), detail = el(app, "settingsDetailHeading")
            let form = el(app, "settingsForm")
            XCTAssertTrue(babies.waitForExistence(timeout: 8)); XCTAssertTrue(detail.waitForExistence(timeout: 5)); XCTAssertTrue(form.waitForExistence(timeout: 5))
            babies.waitForSettledFrame(); detail.waitForSettledFrame()
            let card = form.cells.firstMatch
            let rightEdge = card.exists ? card.frame.minX : detail.frame.minX
            print("DUO gutter \(extra): sidebar row \(babies.frame) detail card/heading \(rightEdge)")
            XCTAssertGreaterThanOrEqual(rightEdge - babies.frame.maxX, 20, "a clear gutter across the divider")
            XCTAssertLessThanOrEqual(abs(heading.frame.minY - detail.frame.minY), 1, "headings on one line")
            let mode = extra.isEmpty ? "rail" : "vertical bar"
            keepLayoutShot("settings gutter \(mode)")
            let boundary = el(app, "stats.boundary")
            for _ in 0..<4 where !boundary.isHittable { form.swipeUp() }
            XCTAssertLessThan(boundary.frame.height, 44, "\"Midnight to midnight\" on one line")
            keepLayoutShot("settings boundary \(mode)")
        }
    }

    /// LUL-19: History's list cards and the selected entry's editor do not touch across the hairline (rail stand-in and the vertical-bar Duo).
    @MainActor func testLandscapeHistorySplitHasClearGutterBetweenColumns() throws { try assertHistoryGutter(extra: [:]) }
    @MainActor func testLandscapeHistorySplitHasClearGutterWithTheVerticalBar() throws {
        try assertHistoryGutter(extra: ["LULL_SAFE_TRAILING": "100", "LULL_VERTICAL_BAR_EDGE": "2"])
    }
    @MainActor func openHistoryWithEntry(_ app: XCUIApplication, bar: Bool) throws -> XCUIElement {
        XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 20))
        let tabs = app.buttons.matching(NSPredicate(format: "(label == 'History' OR label == 'Log') AND NOT (identifier BEGINSWITH 'shortcut.' OR identifier BEGINSWITH 'logButton')")).allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty }
        (bar ? try XCTUnwrap(tabs.first) : app.buttons["tab.history"]).tap()
        XCTAssertTrue(el(app, "logList").waitForExistence(timeout: 8))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'logRow.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 8))
        let row = rows.firstMatch
        row.tap()
        XCTAssertTrue(el(app, "saveEvent").waitForExistence(timeout: 8), "the selected entry's editor beside the list")
        el(app, "saveEvent").waitForSettledFrame()
        return row
    }
    @MainActor func assertHistoryGutter(extra: [String: String]) throws {
        let app = try launch("951x669", landscape: true, extra: extra)
        let row = try openHistoryWithEntry(app, bar: !extra.isEmpty)
        let form = el(app, "eventForm")
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        let card = form.cells.firstMatch
        XCTAssertTrue(card.exists, "the editor's first form card")
        print("DUO history gutter \(extra): row \(row.frame) editor card \(card.frame)")
        // LUL-55: [ × ] [ 🗑 ]  Edit  [ Save ] in the detail pane's bar
        let trash = el(app, "deleteEvent"), save = el(app, "saveEvent"), cancel = app.buttons["closeEvent"]
        XCTAssertTrue(trash.isHittable, "the trash in reach without scrolling")
        XCTAssertLessThan(cancel.frame.maxX, trash.frame.minX + 1); XCTAssertLessThan(trash.frame.maxX, save.frame.minX)
        // beside the rail the pane has its own bar; with the vertical bar the split shares one top bar (the × sat over the list on main too)
        if extra.isEmpty { XCTAssertGreaterThan(cancel.frame.minX, row.frame.maxX - 40, "in the detail pane: × \(cancel.frame) row \(row.frame)") }
        XCTAssertGreaterThanOrEqual(card.frame.minX - row.frame.maxX, 20, "a clear gutter card to card across the divider")
        keepLayoutShot("history gutter \(extra.isEmpty ? "rail" : "vertical bar")")
    }
    /// Screenshots of the History split for the pull request (LULL_SHOT_DIR=/path); skipped otherwise.
    @MainActor func testHistorySplitShots() throws {
        let dir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(dir == nil, "LULL_SHOT_DIR not set")
        let cases: [(String, String, [String: String])] = [("duo-rail-951x669", "951x669", [:]),
            ("duo-bar-951x669", "951x669", ["LULL_SAFE_TRAILING": "100", "LULL_VERTICAL_BAR_EDGE": "2"]), ("ipad11-1194x834", "1194x834", [:])]
        for (name, window, extra) in cases {
            let app = try launch(window, landscape: true, extra: extra)
            _ = try openHistoryWithEntry(app, bar: !extra.isEmpty); sleep(1)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir!)/history-\(name).png"))
            app.terminate()
        }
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
            XCTAssertTrue(el(app, "dayRing").waitForExistence(timeout: 8)); chip.waitForSettledFrame()
            let orientation = landscape ? "landscape" : "portrait"
            let home = try XCTUnwrap(shownChip(app), window).frame
            keepLayoutShot("\(orientation) home")
            app.buttons["tab.stats"].tap()
            XCTAssertTrue(el(app, "statsView").waitForExistence(timeout: 8), window); el(app, "statsView").waitForSettledFrame()
            let stats = try XCTUnwrap(shownChip(app), "\(window): a chip on Stats").frame
            print("DUO chip \(window): home \(home) stats \(stats)")
            XCTAssertEqual(stats.minX, home.minX, accuracy: 0.5, "\(window): the same x")
            XCTAssertEqual(stats.minY, home.minY, accuracy: 0.5, "\(window): the same y")
            keepLayoutShot("\(orientation) stats")
            // pinned: it stays put while the page scrolls
            el(app, "statsView").swipeUp()
            if let pinned = shownChip(app) { pinned.waitForSettledFrame(interval: 0.2) }
            XCTAssertEqual(try XCTUnwrap(shownChip(app)).frame.minY, home.minY, accuracy: 0.5, "\(window): pinned above the scroll")
            keepLayoutShot("\(orientation) stats scrolled")
            app.terminate()
        }
    }

    // MARK: Folded: 466

    @MainActor func testTheFoldedScreenIsTheIPhoneLayout() throws {
        let app = try launch("466x1000")
        XCTAssertTrue(el(app, "btn.asleep").waitForExistence(timeout: 10))
        XCTAssertTrue(el(app, "pageDots").waitForExistence(timeout: 5), "the iPhone's two pages")
        XCTAssertTrue(el(app, "logButton").exists, "with the floating bar")
        keepLayoutShot("folded home")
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
            keepLayoutShot("leading safe area \(window)")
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
        keepLayoutShot("trailing strip \(window)")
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
