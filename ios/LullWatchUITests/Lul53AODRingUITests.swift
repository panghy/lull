import XCTest

/// LUL-53 (TF43): the Watch's Always-On ring, driven by the Debug demo (`LULL_WATCH_DEMO=<scenario>`, made-up data and no network; CISO
/// condition 5: mock data only, the demo baby "Arden", never a real name). `LULL_WATCH_AOD=1` draws the wrist-down look on any scenario.
/// The hierarchy and VoiceOver tests always run (in the gate's watch suite). The shot tests run only with `LULL_WATCH_SHOTS=1` in the test
/// runner's environment (`TEST_RUNNER_LULL_WATCH_SHOTS=1` on xcodebuild), so the gate stays lean: they are a separate, manual Mac run on the
/// 42 mm and the 49 mm simulators (and the largest text size), each shot attached to the run (LUL-80) with the screen size in its name, each
/// AOD shot next to its wrist-up one.
final class Lul53AODRingUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// The shots are a manual run: `LULL_WATCH_SHOTS=1`.
    private func requireShotRun() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LULL_WATCH_SHOTS"] == "1", "LULL_WATCH_SHOTS is not set: the shots are a manual run")
    }

    /// The demo app at `scenario`, wrist down or up; `largestText` for the biggest Watch text size.
    @MainActor private func launch(_ scenario: String, aod: Bool, largestText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_WATCH_DEMO": scenario, "LULL_WATCH_AOD": aod ? "1" : "0"]
        if largestText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        return app
    }

    @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor private func attach(_ app: XCUIApplication, _ name: String) {
        let size = app.windows.firstMatch.frame.size
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "LUL-53 \(name) \(Int(size.width))x\(Int(size.height))"
        a.lifetime = .keepAlways
        add(a)
    }

    // MARK: The hierarchy wrist down

    @MainActor func testWristDownTheTilesAndThePillLeaveTheHierarchy() {
        let up = launch("nap", aod: false)
        XCTAssertTrue(element(up, "primaryPill").waitForExistence(timeout: 10), "wrist up: the pill is there (the control)")
        XCTAssertTrue(element(up, "watchTile").exists, "wrist up: the tiles are there")
        XCTAssertFalse(element(up, "aodRing").exists)
        up.terminate()

        let down = launch("nap", aod: true)
        let ring = element(down, "aodRing")
        XCTAssertTrue(ring.waitForExistence(timeout: 10), "wrist down: the ring")
        XCTAssertFalse(element(down, "primaryPill").exists, "no pill: not in the hierarchy, so no hit target and no VoiceOver focus")
        XCTAssertFalse(element(down, "watchTile").exists, "no tiles")
        XCTAssertFalse(element(down, "undoPill").exists)
        XCTAssertEqual(down.buttons.count, 0, "nothing to tap wrist down")
        // VoiceOver reads the label, the timer and the subline, in that order; the subline is the elapsed line (E&R: as Watch Now), in words
        let label = ring.label
        let parts = label.components(separatedBy: ", ")
        XCTAssertEqual(parts.count, 3, "label, timer, subline: \(label)")
        XCTAssertEqual(parts.first, "Wake in", label)
        XCTAssertTrue(parts[1].hasSuffix("minutes"), label)
        XCTAssertTrue(parts[2].hasPrefix("Asleep ") && parts[2].hasSuffix("minutes"), "the elapsed line, never \"38m\": \(label)")
    }

    @MainActor func testTheBreastCardWristDownIsTheRingToo() {
        let app = launch("breastrun", aod: true)
        let ring = element(app, "aodRing")
        XCTAssertTrue(ring.waitForExistence(timeout: 10))
        XCTAssertTrue(ring.label.hasPrefix("Feeding, Left, "), ring.label)
        XCTAssertTrue(ring.label.contains("Started "), ring.label)
        XCTAssertFalse(app.buttons["Done"].exists, "no Done wrist down")
        // P&D should-fix: the sheet's close ✕ stayed bright over the baby header; wrist down it leaves the tree
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label ==[c] 'Close' OR identifier ==[c] 'Close' OR label ==[c] 'Cancel'")).firstMatch.exists,
                       "no close button wrist down")
        XCTAssertEqual(app.buttons.count, 0, "nothing to tap on the breast card wrist down, not even the close ✕")
    }

    // MARK: Shots for P&D (attached)

    /// (scenario, what it shows): E&R's list plus P&D's (Time to wake, Feed in, Bedtime in, Awake with no plan next to overdue, Feeding with an
    /// unknown side).
    static let shots: [(String, String)] = [
        ("wakein", "wake-in-under-60m"), ("asleeplong", "asleep-60m-plus"), ("precue", "nap-in"), ("overdue", "overdue"),
        ("noplan", "awake-no-plan-halo"), ("timetowake", "time-to-wake"), ("feedin", "feed-in"), ("bedtimein", "bedtime-in"),
        ("nursing", "feeding-left-now"), ("nursingright", "feeding-right-now"), ("nursingnoside", "feeding-unknown-side-now"),
        ("breastrun", "feeding-left-breast-card"),
    ]

    @MainActor func testShotsWristDownNextToWristUp() throws {
        try requireShotRun()
        for (scenario, name) in Self.shots {
            for aod in [true, false] {
                let app = launch(scenario, aod: aod)
                let ready = aod ? element(app, "aodRing") : element(app, scenario == "breastrun" ? "breastCard" : "primaryPill")
                XCTAssertTrue(ready.waitForExistence(timeout: 10), "\(scenario) aod=\(aod)")
                sleep(1)
                attach(app, "\(name) \(aod ? "aod" : "wrist-up")")
                app.terminate()
            }
        }
    }

    /// The 42 mm check at the largest text size: the label, the timer and the subline still fit inside the ring (run on the 42 mm simulator).
    @MainActor func testShotsAtTheLargestTextSize() throws {
        try requireShotRun()
        for (scenario, name) in [("wakein", "wake-in"), ("nursing", "feeding-left")] {
            for aod in [true, false] {
                let app = launch(scenario, aod: aod, largestText: true)
                if aod {
                    let ring = element(app, "aodRing")
                    XCTAssertTrue(ring.waitForExistence(timeout: 10))
                    let window = app.windows.firstMatch.frame
                    XCTAssertTrue(window.contains(ring.frame), "the ring fits the screen: \(ring.frame) in \(window)")
                } else {
                    XCTAssertTrue(element(app, "primaryPill").waitForExistence(timeout: 10))
                }
                sleep(1)
                attach(app, "\(name) largest-text \(aod ? "aod" : "wrist-up")")
                app.terminate()
            }
        }
    }
}
