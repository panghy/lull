import XCTest

/// LUL-73: a ring badge's editor on the iPad opens under the badge if it fits, else over it, else beside it, else as the card
/// (RingPopover.placement; the geometry is unit-tested in RingPopoverOrderTests). Here, on the real iPad, the one case the old rule missed:
/// the 7:20 bottle, low on the left of the ring, whose editor fits neither under nor over it. Whatever opens, the popover never covers the
/// badge and is whole on the screen; at the largest text size (accessibility5) the mini has no room beside it either, so the card.
final class BadgeEditorPlacementUITests: XCTestCase {
    @MainActor func launch(textSize: String?) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_EARLY_FEED": "1", "LULL_UITEST_NO_ANIM": "1"]
        if let textSize { app.launchArguments = ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launch()
        return app
    }

    /// The open popover's frame once it has settled (the same across two reads 0.2 s apart, within 3 s), or nil when none opens (the card).
    @MainActor static func settledPopover(_ app: XCUIApplication, timeout: TimeInterval = 2) -> CGRect? {
        let popover = app.popovers.firstMatch
        guard popover.waitForExistence(timeout: timeout) else { return nil }
        var last = popover.frame
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            usleep(200_000)
            guard popover.exists else { return nil }
            let now = popover.frame
            if now == last { return now }
            last = now
        }
        return last
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait; super.tearDown() }

    @MainActor func testALowBadgesEditorOpensBesideItOrAsTheCardNeverOverIt() throws {
        let shots = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"]
        if let shots { try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true) }
        for (orientation, o) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            for (size, s) in [(nil, "default"), ("UICTContentSizeCategoryAccessibilityXXXL", "ax5")] as [(String?, String)] {
                XCUIDevice.shared.orientation = orientation
                let app = try launch(textSize: size)
                let badge = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'ring.entry' AND label CONTAINS '7:20'")).firstMatch
                XCTAssertTrue(badge.waitForExistence(timeout: 8))
                let window = app.windows.firstMatch.frame, b = badge.frame
                badge.tap()
                let save = app.buttons["saveEvent"]
                XCTAssertTrue(save.waitForExistence(timeout: 5), "the editor (\(o), \(s))")
                let popover = Self.settledPopover(app)
                let what = popover.map { p in p.minY >= b.maxY - 1 ? "under" : p.maxY <= b.minY + 1 ? "over" : "beside" } ?? "card"
                print("LUL-73 \(o) \(s): window \(window) badge \(b) → \(what) \(popover.map { "\($0)" } ?? "")")
                if let p = popover {
                    // 1. never over its badge; 2. whole on the screen
                    XCTAssertFalse(p.insetBy(dx: 1, dy: 1).intersects(b), "the popover covers its badge (\(o), \(s)): \(p) vs \(b)")
                    XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(p), "the popover runs off the screen (\(o), \(s)): \(p)")
                }
                // 3. at accessibility5 the mini has no room beside the badge for the editor: the card
                if size != nil && min(window.width, window.height) < 800 {
                    XCTAssertNil(popover, "accessibility5 on an iPad mini: the card, not a popover (\(o))")
                }
                // the case the old rule missed: on the mini in portrait at the default size, the editor opens beside the badge
                if size == nil && orientation == .portrait && min(window.width, window.height) < 800 {
                    XCTAssertEqual(what, "beside", "the mini in portrait: beside the 7:20 bottle (\(String(describing: popover)) vs \(b))")
                    if let p = popover { XCTAssertGreaterThanOrEqual(p.minX, b.maxX - 1, "to its right, the side away from the ring's centre") }
                }
                XCTAssertTrue(save.isHittable, "Save within reach (\(o), \(s))")
                if let shots {
                    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shots)/badge-editor-\(o)-\(s).png"))
                }
                app.terminate()
            }
        }
    }

    /// LUL-73 P&D checks at accessibility5, the 7:20 bottle's editor (the mini's card; the 13 inch's 600 × 900 popover beside the badge):
    /// the time row keeps its Now (on its own line), and the body scrolls inside the card or popover so "When" and the note come into
    /// reach while Save, in the header, stays hittable. On the 13 inch the popover is no taller than 900 points, whole on the screen and
    /// clear of its badge (item 7: content taller than that would push it off the screen or over the badge).
    @MainActor func testAtAccessibility5NowAndTheNoteAreReachableAndSaveStaysHittable() throws {
        let shots = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"]
        if let shots { try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true) }
        for (orientation, o) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            let app = try launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
            let badge = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'ring.entry' AND label CONTAINS '7:20'")).firstMatch
            XCTAssertTrue(badge.waitForExistence(timeout: 8))
            let window = app.windows.firstMatch.frame, b = badge.frame
            badge.tap()
            let save = app.buttons["saveEvent"]
            XCTAssertTrue(save.waitForExistence(timeout: 5), "the editor (\(o))")
            let popover = Self.settledPopover(app)
            print("LUL-73 ax5 \(o): window \(window) badge \(b) → \(popover.map { "\($0)" } ?? "card")")
            if min(window.width, window.height) > 1000 {
                // the 13 inch: the 600 × 900 popover beside its badge (item 7)
                let p = try XCTUnwrap(popover, "the 13 inch at accessibility5: a popover (\(o))")
                XCTAssertLessThanOrEqual(p.height, 900 + 1, "no taller than its 900 points (\(o)): \(p)")
                XCTAssertGreaterThanOrEqual(p.height, 900 - 10, "and not squashed (\(o)): \(p)")
                XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(p), "whole on the screen (\(o)): \(p)")
                XCTAssertFalse(p.insetBy(dx: 1, dy: 1).intersects(b), "clear of its badge (\(o)): \(p) vs \(b)")
            }
            let form = app.descendants(matching: .any)["eventForm"].firstMatch
            XCTAssertTrue(form.waitForExistence(timeout: 3))
            // in view: whole inside the window, the popover (or the card's body), and under the header's Save; isHittable alone passes a
            // row cut by the popover's edge (the reviewer's "no Now")
            let bounds = (popover ?? form.frame).intersection(window)
            let inView = { (e: XCUIElement) -> Bool in
                e.exists && e.isHittable && bounds.insetBy(dx: -1, dy: -1).contains(e.frame) && e.frame.minY >= save.frame.maxY - 1
            }
            // item 8: the time row keeps its Now (its own line from the accessibility sizes), scrolled into view if need be
            let now = app.buttons["start.now"]
            XCTAssertTrue(Self.scroll(form, until: now, inView: inView),
                          "Now in view (\(o)): \(now.exists ? "\(now.frame)" : "missing") in \(bounds)")
            XCTAssertTrue(save.isHittable, "Save stays hittable while Now is in view (\(o))")
            if let shots {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shots)/ax5-\(popover == nil ? "card" : "popover")-now-\(o).png"))
            }
            // item 9: the note, at the bottom, scrolls into view; Save (in the header) stays hittable
            let note = app.descendants(matching: .any)["editNote"].firstMatch
            XCTAssertTrue(Self.scroll(form, until: note, inView: inView),
                          "the note in view (\(o)): \(note.exists ? "\(note.frame)" : "missing") in \(bounds), form \(form.frame)")
            XCTAssertTrue(save.isHittable, "Save stays hittable with the body scrolled to the note (\(o))")
            XCTAssertTrue(app.descendants(matching: .any)["start.readout"].firstMatch.label.contains("7:20"), "scrolling left the time alone (\(o))")
            if let shots {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shots)/ax5-\(popover == nil ? "card" : "popover")-note-\(o).png"))
            }
            app.terminate()
        }
    }

    /// Drags the body up 200 points at a time (bounded, so a row is not skipped past) until the element is in view.
    @MainActor static func scroll(_ form: XCUIElement, until e: XCUIElement, inView: (XCUIElement) -> Bool) -> Bool {
        for _ in 0..<12 {
            if inView(e) { return true }
            // on the body's left margin, clear of the buttons (a held ±1/±5 repeats: a drag on one changes the time, not the scroll)
            let start = form.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.75)).withOffset(CGVector(dx: 6, dy: 0))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -200)), withVelocity: 600, thenHoldForDuration: 0.3)
        }
        return inView(e)
    }

    /// Screenshots for P&D (set TEST_RUNNER_LULL_SHOTS_DIR): in landscape on the mini the 700 pt editor fits nowhere (the card, above), so
    /// the popover beside its target there is a nap's card: each nap is tapped until one opens beside its badge.
    @MainActor func testScreenshotOfABesidePopoverInLandscape() throws {
        guard let shots = ProcessInfo.processInfo.environment["LULL_SHOTS_DIR"] else { throw XCTSkip("no LULL_SHOTS_DIR") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(textSize: nil)
        let naps = app.descendants(matching: .any).matching(identifier: "ring.sleep")
        XCTAssertTrue(naps.firstMatch.waitForExistence(timeout: 8))
        for i in 0..<naps.count {
            let nap = naps.element(boundBy: i), b = nap.frame
            nap.tap()
            if let p = Self.settledPopover(app) {
                print("LUL-73 landscape nap \(i): badge \(b) → \(p)")
                if p.minX >= b.maxX - 1 || p.maxX <= b.minX + 1 {
                    XCTAssertFalse(p.insetBy(dx: 1, dy: 1).intersects(b)); XCTAssertTrue(app.windows.firstMatch.frame.contains(p))
                    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shots)/beside-landscape-nap.png"))
                    return
                }
            }
            // close it: the popover's ×, else (a card) its Cancel, else a swipe down; then wait for it to go
            let close = app.descendants(matching: .any)["padPopover.close"].firstMatch, cancel = app.buttons["closeEvent"]
            if close.exists { close.tap() } else if cancel.exists { cancel.tap() } else { app.windows.firstMatch.swipeDown() }
            XCTAssertTrue(app.popovers.firstMatch.waitForNonExistence(timeout: 3), "the nap's popup closes")
        }
        XCTFail("no nap opened beside its badge")
    }
}
