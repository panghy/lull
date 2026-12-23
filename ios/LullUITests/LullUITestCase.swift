import XCTest

/// The shared launch and query helpers of the main UI test classes. It has no tests of its own: the tests live in one class per
/// area (SleepCardsUITests, HistoryUITests, ...) so the parallel runner can spread them across simulator clones (LUL-62).
class LullUITestCase: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// LUL-84: the app runs without animations (LULL_UITEST_NO_ANIM), so a test waits for no transition; it checks the same states.
    /// A class whose guard could depend on an animation in flight keeps them: ChatUITests (the LUL-63 freeze), BabiesUITests (the
    /// pinned section's layout loop), OnboardingUITests (the today step's exclusivity crash) and LogGlassUITests (the glass it measures).
    class var withoutAnimations: Bool { true }

    @MainActor func launch(now: String = "2026-12-08T14:10", extra: [String: String] = [:]) -> XCUIApplication {
        // these tests were written for the phone's portrait: on an iPad they start upright too (the device keeps the last test's orientation)
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        let speed = Self.withoutAnimations ? ["LULL_UITEST_NO_ANIM": "1"] : [:]
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now].merging(speed) { $1 }.merging(extra) { $1 }
        app.launch()
        return app
    }

    /// Closes the open card (Asleep, Awake, Stirring, Feeding) as a person does: a swipe down. The cards have no Cancel.
    @MainActor func closeCard(_ app: XCUIApplication) {
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'card.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "a card is open")
        let id = card.identifier
        let top = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 600)))
        XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.waitForNonExistence(timeout: 2), "the card closed")
    }

    @MainActor func tap(_ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let el = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(el.waitForExistence(timeout: 8), "\(id) not found", file: file, line: line)
        // the sleep buttons are locked for up to 15 s while the plan for the last change is on its way: wait for them
        let deadline = Date().addingTimeInterval(16)
        while !el.isEnabled && Date() < deadline { usleep(200_000) }
        el.tap()
    }

    /// Chat and History show whose log and chat they are: the same name chip and switcher as Home.
    /// The chip on the page that shows (a page kept alive behind it can still be in the query).
    @MainActor func shownChip(_ app: XCUIApplication) -> XCUIElement {
        let chips = app.buttons.matching(identifier: "babyChip")
        XCTAssertTrue(chips.firstMatch.waitForExistence(timeout: 8))
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if let c = chips.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return c }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return chips.firstMatch
    }

    /// Waits out the 15 s lock after a sleep change, as the Home buttons do.
    @MainActor func waitEnabled(_ e: XCUIElement) {
        XCTAssertTrue(e.waitForExistence(timeout: 8))
        let deadline = Date().addingTimeInterval(16)
        while !e.isEnabled && Date() < deadline { usleep(200_000) }
    }

    /// How far a card's main action must stay above the screen's bottom edge: 30 pt, clear of the home indicator, on a phone that has
    /// one (812 pt tall or more); the card's own 12 pt padding on one without (the SE, 667 pt tall, whose bottom inset is 0).
    static func bottomClearance(_ window: CGRect) -> CGFloat { window.height >= 812 ? 30 : 12 }

    @MainActor func launchOnboarding(extra: [String: String] = [:]) -> XCUIApplication {
        launch(extra: ["LULL_ONBOARDING": "1", "LULL_TIER": "byok"].merging(extra) { $1 })
    }

    @MainActor func exists(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 8) -> Bool {
        app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: timeout)
    }

    /// Settings has opened: its first section (Babies, with Add baby) shows.
    @MainActor func settingsOpened(_ app: XCUIApplication) -> Bool { exists(app, "addBaby") }

    /// A Settings row below the first screenful: Model & key sits under Babies, Stats and Subscription (#197), and the list builds a row only
    /// near the screen, so scroll down to it (slowly: a fast swipe flings a small screen past it).
    @MainActor @discardableResult func settingsRow(_ app: XCUIApplication, _ id: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let el = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(settingsOpened(app), "Settings opened", file: file, line: line)
        for _ in 0..<8 where !(el.exists && el.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(el.exists && el.isHittable, "\(id) in Settings", file: file, line: line)
        return el
    }

    /// The on-screen keyboard is up and has stopped moving (the same frame on two looks in a row).
    @MainActor func waitKeyboardSettled(_ app: XCUIApplication, timeout: TimeInterval = 8) -> Bool {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: timeout) else { return false }
        let end = Date().addingTimeInterval(timeout)
        var last = CGRect.null
        while Date() < end {
            let f = keyboard.exists ? keyboard.frame : .null
            if !f.isEmpty, f == last { return true }
            last = f
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    @MainActor func waitHittable(_ el: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if el.exists && el.isHittable { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return false
    }
}

extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: self)
        return XCTWaiter().wait(for: [e], timeout: timeout) == .completed
    }

    /// Polls until `(try? snapshot())?.frame` is non-empty and matches across two reads `interval` seconds apart (within 0.5 pt), up to
    /// `timeout` (LUL-84). Reads via `try? snapshot()` so a transiently unmounted element retries cleanly instead of throwing.
    @MainActor @discardableResult func waitForSettledFrame(interval: TimeInterval = 0.15, timeout: TimeInterval = 5) -> CGRect {
        func close(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
                && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
        }
        var last: CGRect? = (try? snapshot())?.frame
        if let l = last, l.isEmpty { last = nil }
        let end = Date().addingTimeInterval(timeout)
        let step = UInt32(max(50_000, Int(interval * 1_000_000)))
        while Date() < end {
            usleep(step)
            guard let now = (try? snapshot())?.frame, !now.isEmpty else {
                last = nil
                continue
            }
            if let prev = last, close(now, prev) { return now }
            last = now
        }
        return last ?? .zero
    }
}

extension XCUIApplication {
    /// Polls until the main window's aspect matches `landscape` (width > height) or portrait (height > width), matching
    /// `ChatComposerUITests` (LUL-84).
    @MainActor @discardableResult func waitForOrientation(landscape: Bool, timeout: TimeInterval = 5) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let f = windows.firstMatch.frame
            if !f.isEmpty && (landscape ? f.width > f.height : f.height > f.width) { return true }
            usleep(100_000)
        }
        let f = windows.firstMatch.frame
        return !f.isEmpty && (landscape ? f.width > f.height : f.height > f.width)
    }

    /// Polls `condition` every `interval` seconds until it returns `true` or `timeout` elapses (LUL-84).
    @MainActor @discardableResult func waitUntil(timeout: TimeInterval = 3, interval: TimeInterval = 0.1, _ condition: @MainActor () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        let step = UInt32(max(50_000, Int(interval * 1_000_000)))
        while Date() < end {
            if condition() { return true }
            usleep(step)
        }
        return condition()
    }
}
