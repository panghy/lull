import XCTest

/// LUL-73: a ring badge's editor on the iPad opens under the badge if it fits, else over it, else beside it, else as the card
/// (RingPopover.placement; the geometry is unit-tested in RingPopoverOrderTests). Here, on the real iPad, the one case the old rule missed:
/// the 7:20 bottle, low on the left of the ring, whose editor fits neither under nor over it. Whatever opens, the popover never covers the
/// badge and is whole on the screen; at the largest text size (accessibility5) the mini has no room beside it either, so the card.
final class BadgeEditorPlacementUITests: XCTestCase {
    @MainActor func launch(textSize: String?) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10", "LULL_EARLY_FEED": "1"]
        if let textSize { app.launchArguments = ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launch()
        return app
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
                sleep(1)
                let popover = app.popovers.count > 0 ? app.popovers.firstMatch.frame : nil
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
                XCTAssertTrue(save.isHittable, "Save within reach (\(o), \(s))")
                if let shots {
                    try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shots)/badge-editor-\(o)-\(s).png"))
                }
                app.terminate()
            }
        }
    }
}
