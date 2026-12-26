import XCTest

/// The large-text audit's screens (the iPhone Duo's outer display and the iPad mini, at AX2): saved as screenshots when LULL_SHOT_DIR is
/// set (TEST_RUNNER_LULL_SHOT_DIR), skipped otherwise. LULL_SHOT_TAG prefixes the names ("before", "after").
final class LargeTextAuditShots: XCTestCase {
    static let ax2 = "UICTContentSizeCategoryAccessibilityL"

    @MainActor func launch(_ extra: [String: String] = [:], category: String = ax2) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", category]
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 10), "\(id) not found")
        e.tap()
    }

    @MainActor func testAuditShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tag = env["LULL_SHOT_TAG"] ?? "shot"
        let only = env["LULL_SHOT_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        func want(_ name: String) -> Bool { only == nil || only!.contains(name) }
        func shot(_ app: XCUIApplication, _ name: String) {
            sleep(1)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(name).png"))
        }
        var app: XCUIApplication
        if want("chat") {
            app = launch(["LULL_SHEET": "chat"])
            tap(app, "chatInput"); app.typeText("Is the afternoon nap still on track?")
            tap(app, "chatSend"); sleep(3)
            if app.keyboards.firstMatch.exists { el(app, "chatScroll").swipeDown() }
            shot(app, "chat"); app.terminate()
        }
        if want("feeding") {
            app = launch(); tap(app, "btn.feeding"); sleep(1); shot(app, "feeding"); app.terminate()
        }
        if want("asleep") {
            app = launch(); tap(app, "btn.asleep"); XCTAssertTrue(el(app, "confirm.asleep").waitForExistence(timeout: 8)); shot(app, "asleep-card")
            tap(app, "confirm.asleep"); sleep(2)
            tap(app, "btn.stirring"); sleep(1); shot(app, "stir-card"); app.terminate()
        }
        if want("calendar") {
            app = launch(["LULL_SHEET": "list"]); tap(app, "weekCalendar"); sleep(1); shot(app, "history-calendar"); app.terminate()
        }
        if want("historyEnd") {
            app = launch(["LULL_SHEET": "list"]); tap(app, "weekPrev"); sleep(1)
            if !el(app, "addForDay").exists { app.swipeUp(); app.swipeUp() }
            shot(app, "history-empty"); app.terminate()
            app = launch(["LULL_SHEET": "list"]); sleep(1)
            for _ in 0..<4 { app.swipeUp() }
            shot(app, "history-bottom"); app.terminate()
        }
        if want("editor") {
            app = launch(["LULL_SHEET": "list"])
            let row = app.descendants(matching: .any).matching(identifier: "logRow.sleep").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10)); row.tap(); sleep(1); shot(app, "sleep-editor")
            app.swipeUp(); shot(app, "sleep-editor-end"); app.terminate()
            app = launch(["LULL_SHEET": "list"])
            let bottle = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'logRow.' AND label CONTAINS[c] 'bottle'")).firstMatch
            if bottle.waitForExistence(timeout: 10) { bottle.tap(); sleep(1); shot(app, "bottle-editor"); app.swipeUp(); shot(app, "bottle-editor-end") }
            app.terminate()
        }
        if want("settings") {
            app = launch(["LULL_SHEET": "settings", "LULL_BABIES": "2"]); sleep(2); shot(app, "settings-top")
            for _ in 0..<6 { app.swipeUp() }
            shot(app, "settings-bottom"); app.terminate()
            app = launch(["LULL_SHEET": "settings", "LULL_BABIES": "2"])
            let theo = el(app, "babyRow.Theo")
            XCTAssertTrue(theo.waitForExistence(timeout: 10)); theo.tap(); XCTAssertTrue(el(app, "babyCancel").waitForExistence(timeout: 5)); sleep(1); shot(app, "baby-card")
            app.swipeUp(); shot(app, "baby-card-end"); app.terminate()
            app = launch(["LULL_SHEET": "settings", "LULL_BABIES": "2"]); tap(app, "addBaby"); sleep(1); shot(app, "add-baby")
            app.swipeUp(); shot(app, "add-baby-end"); app.terminate()
        }
        if want("awake") {
            app = launch(); tap(app, "btn.asleep"); tap(app, "confirm.asleep"); sleep(2); shot(app, "home-asleep")
            let awake = app.buttons["btn.awake"]
            XCTAssertTrue(awake.waitForExistence(timeout: 5))
            print("AUDIT btn.awake hittable=\(awake.isHittable) frame=\(awake.frame)")
            app.terminate()
            app = launch()
            let planned = app.descendants(matching: .any).matching(identifier: "ring.planned").firstMatch
            if planned.waitForExistence(timeout: 8) { print("AUDIT ring.planned hittable=\(planned.isHittable) frame=\(planned.frame)") }
            app.terminate()
        }
    }
}

extension LargeTextAuditShots {
    /// The iPad in landscape: a planned nap's and a predicted feed's cards, beside the ring (default text size). XCUITest saves landscape
    /// screenshots sideways, so each state drops /tmp/lanec-land-<n> and waits while the shell takes it with simctl.
    @MainActor func testLandscapePopoverShots() throws {
        guard ProcessInfo.processInfo.environment["LULL_SHOT_DIR"] != nil else { throw XCTSkip("LULL_SHOT_DIR not set") }
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        func mark(_ n: Int) { FileManager.default.createFile(atPath: "/tmp/lanec-land-\(n)", contents: nil); sleep(4) }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(["LULL_FEED_PREDICTIONS": "1"], category: "UICTContentSizeCategoryL")
        let planned = app.descendants(matching: .any).matching(identifier: "ring.planned").firstMatch
        XCTAssertTrue(planned.waitForExistence(timeout: 10)); planned.tap(); sleep(2); mark(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap(); sleep(1)
        let ghost = app.descendants(matching: .any).matching(identifier: "ring.predicted").firstMatch
        XCTAssertTrue(ghost.waitForExistence(timeout: 5)); ghost.tap(); sleep(2); mark(2)
    }
}

/// Regressions from the large-text audit (the Duo's outer display and the iPad mini at AX2; any device runs them).
final class LargeTextAuditUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", LargeTextAuditShots.ax2]
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    /// The top of the floating tab bar (the window's bottom when the bar is a rail or hidden).
    @MainActor func barTop(_ app: XCUIApplication) -> CGFloat {
        let tabs = ["tab.home", "tab.chat", "tab.history", "tab.settings"].map { app.buttons[$0] }.filter { $0.exists && !$0.frame.isEmpty }
        let window = app.windows.firstMatch.frame
        guard let top = tabs.map(\.frame.minY).min(), top > window.midY else { return window.maxY }
        return top - 8
    }

    /// History: an empty day's "Add an entry", scrolled to, ends above the floating tab bar.
    @MainActor func testHistoryScrollsClearOfTheTabBar() {
        let app = launch(["LULL_SHEET": "list"])
        let prev = el(app, "weekPrev")
        XCTAssertTrue(prev.waitForExistence(timeout: 10)); prev.tap()
        let add = el(app, "addForDay")
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        for _ in 0..<4 { app.swipeUp() }
        print("AUDIT addForDay \(add.frame) barTop \(barTop(app)) window \(app.windows.firstMatch.frame)")
        XCTAssertLessThanOrEqual(add.frame.maxY, barTop(app) + 1, "Add an entry ends above the tab bar")
    }

    /// A label on one line is wider than it is tall; "No / w" or "2:10 / PM" was not.
    @MainActor func assertOneLine(_ e: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: 8), "\(what) not found", file: file, line: line)
        XCTAssertGreaterThan(e.frame.width, e.frame.height, "\(what) is on one line: \(e.frame)", file: file, line: line)
    }

    /// The feeding card's Now gets its own row at AX2; the Asleep and Stirring cards keep their time on one line.
    @MainActor func testNowAndTheTimeStayOnOneLine() {
        var app = launch()
        el(app, "btn.feeding").tap()
        assertOneLine(app.buttons["start.now"], "Feeding: Now")
        assertOneLine(app.staticTexts["start.readout"], "Feeding: the time")
        app.terminate()
        app = launch()
        // the cards use the one picker (option B) now: the large time, never wrapped ("2:10 / PM")
        el(app, "btn.asleep").tap()
        XCTAssertTrue(app.staticTexts["start.readout"].waitForExistence(timeout: 8))
        assertOneLine(app.staticTexts["start.readout"], "Asleep: the time")
        el(app, "confirm.asleep").tap()
        XCTAssertTrue(el(app, "btn.stirring").waitForExistence(timeout: 8)); el(app, "btn.stirring").tap()
        XCTAssertTrue(app.staticTexts["start.readout"].waitForExistence(timeout: 8))
        assertOneLine(app.staticTexts["start.readout"], "Stirring: the time")
    }

    /// Ask: the state pill is whole (under the chip when it does not fit beside it), on the screen, and clear of the chip.
    @MainActor func testTheChatPillIsWholeAndOnTheScreen() {
        let app = launch(["LULL_SHEET": "chat"])
        let pill = el(app, "chatStatePill")
        XCTAssertTrue(pill.waitForExistence(timeout: 10))
        let w = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(pill.frame.maxX, w.maxX + 1, "on the screen: \(pill.frame)")
        assertOneLine(pill, "the pill")
        let chip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'babyChip'")).firstMatch
        XCTAssertTrue(chip.exists)
        XCTAssertFalse(chip.frame.intersects(pill.frame), "clear of the chip")
        XCTAssertLessThanOrEqual(pill.frame.height, chip.frame.height * 1.3, "one line, as tall as the chip: \(pill.frame) vs \(chip.frame)")
    }

    /// The iPad in landscape: a ring card opens beside its target where there is room, never over the centre's countdown.
    @MainActor func testInLandscapeRingCardsLeaveTheCountdownClear() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_FEED_PREDICTIONS": "1", "LULL_UITEST_NO_ANIM": "1"]
        app.launch()
        let title = app.staticTexts["stateTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        for id in ["ring.planned", "ring.predicted"] {
            let target = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 5), id); target.tap()
            let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'card.'")).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5), "\(id): its card")
            print("AUDIT \(id) card \(card.frame) title \(title.frame)")
            XCTAssertFalse(card.frame.intersects(title.frame), "\(id): the card leaves the countdown clear: \(card.frame) vs \(title.frame)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.97)).tap()
            XCTAssertTrue(card.waitForNonExistence(timeout: 3), "\(id): card dismissed")
        }
    }
}

extension LargeTextAuditShots {
    /// The glass buttons: Home by day and night, the Asleep and Feeding cards, a decision, default text size (LULL_SHOT_TAG names them).
    @MainActor func testGlassShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let level = env["LULL_SHOT_TAG"] ?? "glass"
        let size = "UICTContentSizeCategoryL"
        var frames = ""
        /// Saves the screen, and the frames of the buttons on it (points) for the contrast check.
        func shot(_ name: String) {
            sleep(1)
            let app = XCUIApplication()
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/glass-\(level)-\(name).png"))
            for id in ["btn.asleep", "btn.feeding", "btn.stirring", "btn.awake", "logButton", "confirm.asleep", "side.left", "start.now", "start.minus5",
                       "loc.crib", "loc.contact", "feed.start", "decision.wake_now"] {
                let e = app.buttons[id].firstMatch
                if e.exists, !e.frame.isEmpty { frames += "\(level)-\(name) \(id) \(Int(e.frame.minX)) \(Int(e.frame.minY)) \(Int(e.frame.width)) \(Int(e.frame.height))\n" }
            }
            try? frames.write(toFile: "\(dir)/frames-\(level).txt", atomically: true, encoding: .utf8)
        }
        func open(_ extra: [String: String] = [:]) -> XCUIApplication { launch(extra, category: size) }
        var app = open(); XCTAssertTrue(el(app, "btn.asleep").waitForExistence(timeout: 10)); shot("1-home-day")
        tap(app, "btn.asleep"); XCTAssertTrue(el(app, "confirm.asleep").waitForExistence(timeout: 8)); shot("3-asleep-card"); app.terminate()
        app = open(); tap(app, "btn.feeding"); sleep(1); shot("4-feeding-card"); app.terminate()
        app = open(["LULL_DECISION": "1"]); sleep(3); shot("5-decision"); app.terminate()
        app = open(["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        XCTAssertTrue(el(app, "btn.awake").waitForExistence(timeout: 10)); shot("2-home-night"); app.terminate()
    }
}

/// The glass buttons' labels at WCAG AA, measured on the screen: inside each button, the strongest 0.5% of pixels (the label) against the
/// median (the glass). Text needs 4.5:1; the + is an icon (3:1). Home by day and by night, and the Asleep card.
final class GlassContrastUITests: XCTestCase {
    @MainActor func contrast(_ shot: XCUIScreenshot, _ frame: CGRect, inset: CGFloat) -> Double {
        let image = shot.image
        guard let cg = image.cgImage else { return 0 }
        let scale = CGFloat(cg.width) / image.size.width
        let r = frame.insetBy(dx: inset, dy: inset)
        let x0 = Int(r.minX * scale), y0 = Int(r.minY * scale), w = Int(r.width * scale), h = Int(r.height * scale)
        let rx0 = max(0, x0), ry0 = max(0, y0)
        let rx1 = min(cg.width, x0 + w), ry1 = min(cg.height, y0 + h)
        let cw = rx1 - rx0, ch = ry1 - ry0
        guard cw > 0, ch > 0, let cropped = cg.cropping(to: CGRect(x: rx0, y: ry0, width: cw, height: ch)) else { return 0 }
        var data = [UInt8](repeating: 0, count: cw * ch * 4)
        let ctx = CGContext(data: &data, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        func lin(_ c: UInt8) -> Double { let v = Double(c) / 255; return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var lums: [Double] = []
        lums.reserveCapacity(cw * ch)
        for yy in 0..<ch { for xx in 0..<cw {
            let i = (yy * cw + xx) * 4
            lums.append(0.2126 * lin(data[i]) + 0.7152 * lin(data[i + 1]) + 0.0722 * lin(data[i + 2]))
        } }
        guard !lums.isEmpty else { return 0 }
        lums.sort()
        let bg = lums[lums.count / 2], lo = lums[Int(Double(lums.count) * 0.005)], hi = lums[Int(Double(lums.count) * 0.995)]
        let text = abs(hi - bg) > abs(bg - lo) ? hi : lo
        return (max(bg, text) + 0.05) / (min(bg, text) + 0.05)
    }
    /// A chip's edge against the screen around it: the brightest of a 2 pt band just inside the chip (its stroke, if any) against the
    /// median of a 3 pt band just outside it.
    @MainActor func edgeContrast(_ shot: XCUIScreenshot, _ frame: CGRect) -> Double {
        guard let cg = shot.image.cgImage else { return 0 }
        let scale = CGFloat(cg.width) / shot.image.size.width
        var data = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = CGContext(data: &data, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        func lin(_ c: UInt8) -> Double { let v = Double(c) / 255; return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func lum(_ x: Int, _ y: Int) -> Double? {
            guard x >= 0, y >= 0, x < cg.width, y < cg.height else { return nil }
            let i = (y * cg.width + x) * 4
            return 0.2126 * lin(data[i]) + 0.7152 * lin(data[i + 1]) + 0.0722 * lin(data[i + 2])
        }
        // along the left and right edges, the middle third in height (clear of the rounded ends' corners)
        var inside: [Double] = [], outside: [Double] = []
        let y0 = Int((frame.minY + frame.height / 3) * scale), y1 = Int((frame.maxY - frame.height / 3) * scale)
        for y in y0..<max(y0 + 1, y1) {
            for d in 0..<Int(2 * scale) { if let v = lum(Int(frame.minX * scale) + d, y) { inside.append(v) }; if let v = lum(Int(frame.maxX * scale) - 1 - d, y) { inside.append(v) } }
            for d in Int(1 * scale)..<Int(4 * scale) { if let v = lum(Int(frame.minX * scale) - d, y) { outside.append(v) }; if let v = lum(Int(frame.maxX * scale) + d, y) { outside.append(v) } }
        }
        guard !inside.isEmpty, !outside.isEmpty else { return 0 }
        inside.sort(); outside.sort()
        let edge = inside[Int(Double(inside.count) * 0.9)], around = outside[outside.count / 2]
        return (max(edge, around) + 0.05) / (min(edge, around) + 0.05)
    }

    /// A picked chip says so by more than its tint: its edge (the accent stroke) stands out from what is around it at 3:1 or more
    /// (WCAG 1.4.11), clearly more than an unpicked chip's.
    @MainActor func testAPickedChipHasAVisibleEdge() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("measured on the iPhone") }
        let app = launch()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 10)); app.buttons["btn.asleep"].tap()
        let picked = app.buttons["loc.crib"], other = app.buttons["loc.contact"]
        XCTAssertTrue(picked.waitForExistence(timeout: 8))
        picked.waitForSettledFrame(interval: 0.1, timeout: 3); usleep(350_000)
        let shot = XCUIScreen.main.screenshot()
        let p = edgeContrast(shot, picked.frame), o = edgeContrast(shot, other.frame)
        print("EDGE picked \(String(format: "%.2f", p)) other \(String(format: "%.2f", o))")
        XCTAssertGreaterThanOrEqual(p, 3, "the picked chip's edge")
        XCTAssertGreaterThan(p, o + 1, "picked stands apart from unpicked")
    }

    @MainActor @discardableResult func check(_ app: XCUIApplication, _ ids: [String], minimum: Double = 4.5, inset: CGFloat = 6, _ what: String, shot existingShot: XCUIScreenshot? = nil) -> XCUIScreenshot {
        let shot: XCUIScreenshot
        if let existingShot {
            shot = existingShot
        } else {
            if let first = ids.first { app.buttons[first].firstMatch.waitForSettledFrame(interval: 0.1, timeout: 3) }
            usleep(350_000)
            shot = XCUIScreen.main.screenshot()
        }
        for id in ids {
            let b = app.buttons[id].firstMatch
            XCTAssertTrue(b.exists, "\(what): \(id)")
            let c = contrast(shot, b.frame, inset: inset)
            print("CONTRAST \(what) \(id) \(String(format: "%.2f", c))")
            XCTAssertGreaterThanOrEqual(c, minimum, "\(what): \(id)'s label on its glass")
        }
        return shot
    }
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10"].merging(extra) { $1 }
        app.launch()
        return app
    }

    /// Any element's text on what is behind it (a label, a title), as `check` does for buttons.
    @MainActor @discardableResult func checkText(_ app: XCUIApplication, _ ids: [String], minimum: Double = 4.5, _ what: String) -> XCUIScreenshot {
        if let first = ids.first { app.descendants(matching: .any)[first].firstMatch.waitForSettledFrame(interval: 0.1, timeout: 3) }
        usleep(400_000)
        let shot = XCUIScreen.main.screenshot()
        for id in ids {
            let e = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(e.exists, "\(what): \(id)")
            let c = contrast(shot, e.frame, inset: 0)
            print("CONTRAST \(what) \(id) \(String(format: "%.2f", c))")
            XCTAssertGreaterThanOrEqual(c, minimum, "\(what): \(id) on the glass sheet")
        }
        return shot
    }

    /// Screenshots for the iOS 27 glass review (LUL-62): the bottle and sleep sheets by day and at night (the night mock's sleep is
    /// still open), and the Asleep card (the picked chip, +1 and +5 at now). Set TEST_RUNNER_LULL_SHOT_DIR; skipped otherwise.
    @MainActor func testGlassReviewShots() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("measured on the iPhone") }
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ name: String) {
            sleep(2)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
        let night = ["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"]
        for (extra, when) in [([String: String](), "day"), (night, "night")] {
            var app = launch(extra)
            app.buttons["logButton"].tap(); app.buttons["tile.feed"].tap()
            XCTAssertTrue(app.segmentedControls["feedKind"].waitForExistence(timeout: 8))
            app.segmentedControls["feedKind"].buttons["Bottle"].tap()
            shot("bottle-\(when)")
            app.terminate()
            app = launch(extra)
            app.buttons["logButton"].tap(); app.buttons["tile.sleep"].tap()
            XCTAssertTrue(app.buttons["sleep.save"].waitForExistence(timeout: 8))
            shot("sleep-\(when)")
            app.terminate()
        }
        let app = launch()
        app.buttons["btn.asleep"].tap()
        XCTAssertTrue(app.buttons["start.plus1"].waitForExistence(timeout: 8))
        shot("asleep-card-day")
    }

    /// The Liquid Glass log sheets keep their text AA (4.5:1) over the sky: by day with the sun behind the top of a full-height bottle
    /// sheet, and at night; the main text, the secondary lines and the pinned action.
    @MainActor func testTheGlassLogSheetsTextIsReadable() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("measured on the iPhone") }
        for (extra, when) in [([String: String](), "day"), (["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"], "night")] {
            var app = launch(extra)
            app.buttons["logButton"].tap(); app.buttons["tile.feed"].tap()
            XCTAssertTrue(app.segmentedControls["feedKind"].waitForExistence(timeout: 8))
            app.segmentedControls["feedKind"].buttons["Bottle"].tap()
            let bottleShot = checkText(app, ["card.title", "card.eyebrow", "when.readout", "when.hint", "ml.value"], "bottle, \(when)")
            check(app, ["bottle.save", "ml.120"], "bottle, \(when)", shot: bottleShot)
            app.terminate()
            app = launch(extra)
            app.buttons["logButton"].tap(); app.buttons["tile.sleep"].tap()
            XCTAssertTrue(app.buttons["sleep.save"].waitForExistence(timeout: 8))
            let sleepShot = checkText(app, ["card.title", "card.eyebrow", "start.readout", "start.hint"], "sleep, \(when)")
            // Log sleep is measured by day only (at night the mock's sleep is still open; since LUL-112 a new open sleep asks instead of overlapping)
            check(app, when == "day" ? ["sleep.save", "start.minus5"] : ["start.minus5"], "sleep, \(when)", shot: sleepShot)
            app.terminate()
        }
    }

    /// At now +1 and +5 are off and look it: their labels are at 32% (Liquid Glass ignores an opacity around it, so they once stayed at full
    /// strength), while −1 stays readable.
    @MainActor func testAtNowPlusOneAndPlusFiveAreVisiblyDimmed() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("measured on the iPhone") }
        let app = launch()
        app.buttons["btn.asleep"].tap()
        XCTAssertTrue(app.buttons["start.plus1"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["start.plus1"].isEnabled); XCTAssertFalse(app.buttons["start.plus5"].isEnabled)
        app.buttons["start.plus1"].waitForSettledFrame(interval: 0.1, timeout: 3); usleep(400_000)
        let shot = XCUIScreen.main.screenshot()
        for id in ["start.plus1", "start.plus5", "start.minus1"] {
            print("CONTRAST at now \(id) \(String(format: "%.2f", contrast(shot, app.buttons[id].frame, inset: 6)))")
        }
        // the label at 32%: under 3:1 (it reads as off) and at least four times fainter than −1, which stays at 4.5:1 and up
        let on = contrast(shot, app.buttons["start.minus1"].frame, inset: 6)
        XCTAssertGreaterThanOrEqual(on, 4.5, "−1 readable")
        for id in ["start.plus1", "start.plus5"] {
            let off = contrast(shot, app.buttons[id].frame, inset: 6)
            XCTAssertLessThan(off, 3, "\(id) dimmed")
            XCTAssertLessThan(off * 4, on, "\(id) clearly fainter than −1")
        }
    }

    // MARK: Disabled glass buttons look off (Liquid Glass ignores an opacity around it: they stayed as bright as enabled ones)

    /// A disabled button's label: faint (under 3:1) and at least `factor` times fainter than an enabled one.
    @MainActor func assertDimmed(_ off: Double, than on: Double, factor: Double = 2.5, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        print("CONTRAST \(what) off \(String(format: "%.2f", off)) on \(String(format: "%.2f", on))")
        XCTAssertLessThan(off, 3, "\(what): off looks off", file: file, line: line)
        XCTAssertGreaterThan(on, off * factor, "\(what): clearly fainter than on", file: file, line: line)
    }

    /// The Sleep entry's Log sleep is off while the new sleep overlaps one already logged (the night mock's open night). Since LUL-112 a
    /// new sleep that is still going is not an overlap with the open one (saving asks "still going?"), so this logs a finished sleep
    /// (2:40 to now) inside the open night: that still overlaps.
    @MainActor func testADisabledLogActionIsVisiblyDimmed() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("measured on the iPhone") }
        let app = launch(["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        app.buttons["logButton"].tap(); app.buttons["tile.sleep"].tap()
        let save = app.buttons["sleep.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertTrue(save.isEnabled, "still going: not an overlap with the open night (LUL-112 asks instead)")
        app.buttons["start.minus5"].tap(); app.buttons["start.minus5"].tap()
        let still = app.switches["stillAsleep"]
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        if (still.value as? String) != "0" { still.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertEqual(still.value as? String, "0", "Still asleep is off: the sleep ended now")
        XCTAssertTrue(app.descendants(matching: .any)["overlapWarning"].waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "off while it overlaps")
        save.waitForSettledFrame(interval: 0.1, timeout: 3); usleep(400_000)
        let shot = XCUIScreen.main.screenshot()
        assertDimmed(contrast(shot, save.frame, inset: 6), than: contrast(shot, app.buttons["start.minus5"].frame, inset: 6), "Log sleep")
    }

    /// Send is off with nothing to send; on once there is text.
    @MainActor func testTheSendButtonIsDimmedUntilThereIsSomethingToSend() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("measured on the iPhone") }
        let app = launch(["LULL_SHEET": "chat"])
        let send = app.buttons["chatSend"]
        XCTAssertTrue(send.waitForExistence(timeout: 10)); XCTAssertFalse(send.isEnabled, "nothing to send")
        send.waitForSettledFrame(interval: 0.1, timeout: 3); usleep(400_000)
        let off = contrast(XCUIScreen.main.screenshot(), send.frame, inset: 4)
        app.textFields["chatInput"].tap(); app.textFields["chatInput"].typeText("How is the day going")
        XCTAssertTrue(send.isEnabled)
        usleep(500_000)
        let on = contrast(XCUIScreen.main.screenshot(), send.frame, inset: 4)
        assertDimmed(off, than: on, "Send")
    }

    /// After a sleep change the sleep buttons are locked (up to 15 s) while its plan comes: they look off, then on again.
    @MainActor func testLockedSleepButtonsAreVisiblyDimmed() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("measured on the iPhone") }
        let app = launch(["LULL_SLOW_WRITE": "8"])
        app.buttons["btn.asleep"].tap(); XCTAssertTrue(app.buttons["confirm.asleep"].waitForExistence(timeout: 8)); app.buttons["confirm.asleep"].tap()
        let awake = app.buttons["btn.awake"]
        XCTAssertTrue(awake.waitForExistence(timeout: 8)); XCTAssertFalse(awake.isEnabled, "locked while the plan comes")
        awake.waitForSettledFrame(interval: 0.1, timeout: 3); usleep(350_000)
        let off = contrast(XCUIScreen.main.screenshot(), awake.frame, inset: 6)
        XCTAssertTrue(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: awake)], timeout: 20) == .completed)
        usleep(500_000)
        assertDimmed(off, than: contrast(XCUIScreen.main.screenshot(), awake.frame, inset: 6), "Awake, locked")
    }

    @MainActor func testTheGlassButtonLabelsAreReadable() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("measured on the iPhone") }
        var app = launch()
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 10))
        let dayShot = check(app, ["btn.asleep", "btn.feeding"], "day")
        check(app, ["logButton"], minimum: 3, inset: 14, "day", shot: dayShot)
        app.buttons["btn.asleep"].tap()
        XCTAssertTrue(app.buttons["confirm.asleep"].waitForExistence(timeout: 8))
        check(app, ["confirm.asleep"], "the Asleep card")
        app.terminate()
        app = launch(["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"])
        XCTAssertTrue(app.buttons["btn.awake"].waitForExistence(timeout: 10))
        let nightShot = check(app, ["btn.stirring", "btn.awake"], "night")
        check(app, ["logButton"], minimum: 3, inset: 14, "night", shot: nightShot)
    }
}

extension LargeTextAuditShots {

    /// The decision cards (option A) on Home: Home's own put-down and wake cards at the ideal time, and the server's, at the default size
    /// and at AX2. LULL_SHOT_DIR as above.
    @MainActor func testDecisionCardShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tag = env["LULL_SHOT_TAG"] ?? "decision"
        for (size, name) in [("UICTContentSizeCategoryL", "default"), (Self.ax2, "ax2")] {
            for (extra, what) in [(["LULL_IDEAL": "down"], "putdown"), (["LULL_IDEAL": "wake"], "wake"), (["LULL_DECISION": "1"], "server")] {
                let app = launch(extra, category: size)
                XCTAssertTrue(el(app, "decisionBanner").waitForExistence(timeout: 10), "\(what) at \(name)")
                sleep(2)
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(what)-\(name).png"))
                app.terminate()
            }
        }
    }

    /// The Liquid Glass log sheets with the option B time picker: the Asleep card, the + menu's sleep entry, the breast and bottle forms
    /// (day and night), and the sleep entry at AX2. LULL_SHOT_DIR as above.
    @MainActor func testLogGlassShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tag = env["LULL_SHOT_TAG"] ?? "glass"
        func shot(_ name: String) {
            sleep(2)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(name).png"))
        }
        let l = "UICTContentSizeCategoryL"
        let night = ["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"]
        var app = launch([:], category: l); tap(app, "btn.asleep"); XCTAssertTrue(el(app, "confirm.asleep").waitForExistence(timeout: 8)); shot("1-asleep-card"); app.terminate()
        for (extra, when) in [([String: String](), "day"), (night, "night")] {
            app = launch(extra, category: l); tap(app, "logButton"); tap(app, "tile.sleep")
            XCTAssertTrue(el(app, "sleep.save").waitForExistence(timeout: 8)); for _ in 0..<6 { tap(app, "start.minus5") }; app.switches["stillAsleep"].switches.firstMatch.tap(); shot("2-sleep-\(when)"); app.terminate()
            app = launch(extra, category: l); tap(app, "logButton"); tap(app, "tile.feed")
            XCTAssertTrue(el(app, "feedKind").waitForExistence(timeout: 8))
            app.segmentedControls["feedKind"].buttons["Breast"].tap(); shot("3-breast-\(when)")
            app.segmentedControls["feedKind"].buttons["Bottle"].tap(); shot("4-bottle-\(when)"); app.terminate()
        }
        app = launch([:], category: Self.ax2); tap(app, "logButton"); tap(app, "tile.sleep")
        XCTAssertTrue(el(app, "sleep.save").waitForExistence(timeout: 8)); shot("5-sleep-ax2"); app.terminate()
    }
}

extension LargeTextAuditShots {
    /// Disabled glass buttons: Log sleep off (an overlapping sleep, at night), Send off and on, Awake locked after Asleep. LULL_SHOT_DIR as above.
    @MainActor func testDisabledGlassShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["LULL_SHOT_DIR"], !dir.isEmpty else { throw XCTSkip("LULL_SHOT_DIR not set") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tag = env["LULL_SHOT_TAG"] ?? "off"
        func shot(_ name: String) { sleep(2); try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(tag)-\(name).png")) }
        let l = "UICTContentSizeCategoryL"
        var app = launch(["LULL_NOW": "2026-12-08T02:50", "LULL_PLAN_NIGHT": "open", "LULL_OPEN_NIGHT": "1"], category: l)
        tap(app, "logButton"); tap(app, "tile.sleep"); XCTAssertTrue(el(app, "sleep.save").waitForExistence(timeout: 8))
        // a finished sleep inside the open night overlaps (since LUL-112 a still-going one asks instead, so Save would be on)
        tap(app, "start.minus5"); tap(app, "start.minus5")
        let still = app.switches["stillAsleep"]
        XCTAssertTrue(still.waitForExistence(timeout: 5))
        if (still.value as? String) != "0" { still.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertTrue(app.descendants(matching: .any)["overlapWarning"].waitForExistence(timeout: 5)); shot("1-log-sleep-off"); app.terminate()
        app = launch(["LULL_SHEET": "chat"], category: l)
        XCTAssertTrue(el(app, "chatSend").waitForExistence(timeout: 10)); shot("2-send-off")
        tap(app, "chatInput"); app.textFields["chatInput"].typeText("How is the day going"); shot("3-send-on"); app.terminate()
        app = launch(["LULL_SLOW_WRITE": "8"], category: l)
        tap(app, "btn.asleep"); tap(app, "confirm.asleep"); XCTAssertTrue(el(app, "btn.awake").waitForExistence(timeout: 8)); shot("4-awake-locked")
        app.terminate()
    }
}
