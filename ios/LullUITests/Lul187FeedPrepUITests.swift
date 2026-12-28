import XCTest

/// LUL-187: UI verification for per-caregiver feed prep reminders in Settings → Notifications
/// (1-baby vs multi-baby "Covers all your babies." copy, Owner & Caregiver access, server-synced
/// pre-enabled state, Home bottle log clearing prediction, and AX5 shots).
final class Lul187FeedPrepUITests: LullUITestCase {

    @MainActor private func launchApp(now: String = "2026-12-08T14:10", extra: [String: String] = [:], size: String? = nil) -> XCUIApplication {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        if let size { app.launchArguments = ["-UIPreferredContentSizeCategoryName", size] }
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": now, "LULL_UITEST_NO_ANIM": "1"].merging(extra) { $1 }
        app.launch()
        return app
    }

    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor private func scrollForm(_ app: XCUIApplication) -> XCUIElement {
        let collection = app.collectionViews["settingsForm"].firstMatch
        if collection.exists { return collection }
        let scroll = app.scrollViews["settingsForm"].firstMatch
        if scroll.exists { return scroll }
        return app
    }

    @MainActor private func openNotifications(_ app: XCUIApplication) -> XCUIElement {
        let notifPart = app.buttons["settingsPart.notifications"]
        let formReady = app.descendants(matching: .any)["settingsForm"].firstMatch
        if !notifPart.exists && !formReady.exists {
            let tab = app.buttons["tab.settings"]
            if tab.waitForExistence(timeout: 5) { tab.tap() }
        }
        if notifPart.exists || notifPart.waitForExistence(timeout: 1) {
            notifPart.tap()
        }
        let toggle = app.switches["prepare.toggle"]
        let form = scrollForm(app)
        for _ in 0..<24 where !(toggle.exists && toggle.isHittable) {
            form.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "prepare.toggle in Settings → Notifications")
        XCTAssertTrue(toggle.isHittable, "prepare.toggle is hittable")
        return toggle
    }

    @MainActor private func flipToggle(_ toggle: XCUIElement) {
        let inner = toggle.switches.firstMatch
        if inner.exists && inner.isHittable { inner.tap() } else { toggle.tap() }
    }

    // MARK: 1. Single-baby Settings (Owner & Caregiver)

    @MainActor func testSingleBabySettingsHidesAllBabiesNoteAndToggleWorksForOwnerAndCaregiver() {
        // Owner with 1 baby
        var app = launchApp(extra: ["LULL_SHEET": "settings", "LULL_FEED_PREDICTIONS": "1"])
        var toggle = openNotifications(app)
        XCTAssertEqual(toggle.value as? String, "0", "off by default")
        XCTAssertFalse(app.staticTexts["prepare.allBabiesNote"].exists, "single baby hides 'Covers all your babies.'")
        XCTAssertFalse(app.buttons["prepare.lead"].exists, "How early hidden while off")
        flipToggle(toggle)
        XCTAssertEqual(toggle.value as? String, "1", "owner can toggle on")
        XCTAssertFalse(app.staticTexts["prepare.allBabiesNote"].exists, "still hidden for single baby when on")
        let lead = app.buttons["prepare.lead"]
        let form = scrollForm(app)
        for _ in 0..<4 where !(lead.waitForExistence(timeout: 1) && lead.isHittable) { form.swipeUp(velocity: .slow) }
        XCTAssertTrue(lead.waitForExistence(timeout: 3))
        XCTAssertTrue(lead.label.contains("15 min"), "15 min default: \(lead.label)")
        lead.tap()
        XCTAssertTrue(app.buttons["30 min"].waitForExistence(timeout: 3))
        app.buttons["30 min"].tap()
        XCTAssertTrue(app.buttons["prepare.lead"].label.contains("30 min"), app.buttons["prepare.lead"].label)
        app.terminate()

        // Caregiver with 1 baby: per-caregiver toggle is fully interactive (not owner-only)
        app = launchApp(extra: ["LULL_SHEET": "settings", "LULL_FAMILY": "caregiver", "LULL_FEED_PREDICTIONS": "1"])
        toggle = openNotifications(app)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(app.staticTexts["prepare.allBabiesNote"].exists, "single baby caregiver hides all-babies note")
        flipToggle(toggle)
        XCTAssertEqual(toggle.value as? String, "1", "caregiver can turn on their own bottle prep reminders")
        let cgLead = app.buttons["prepare.lead"]
        let cgForm = scrollForm(app)
        for _ in 0..<4 where !(cgLead.waitForExistence(timeout: 1) && cgLead.isHittable) { cgForm.swipeUp(velocity: .slow) }
        XCTAssertTrue(cgLead.waitForExistence(timeout: 3))
        cgLead.tap()
        XCTAssertTrue(app.buttons["20 min"].waitForExistence(timeout: 3))
        app.buttons["20 min"].tap()
        XCTAssertTrue(app.buttons["prepare.lead"].label.contains("20 min"), app.buttons["prepare.lead"].label)
    }

    // MARK: 2. Multi-baby Settings shows "Covers all your babies."

    @MainActor func testMultiBabySettingsShowsCoversAllYourBabiesNote() {
        let app = launchApp(extra: ["LULL_SHEET": "settings", "LULL_BABIES": "2"])
        let toggle = openNotifications(app)
        let note = app.staticTexts["prepare.allBabiesNote"]
        let form = scrollForm(app)
        for _ in 0..<3 where !(note.exists && note.isHittable) { form.swipeUp(velocity: .slow) }
        XCTAssertTrue(note.waitForExistence(timeout: 5), "'Covers all your babies.' shown for 2+ babies")
        XCTAssertEqual(note.label, "Covers all your babies.")
        XCTAssertGreaterThanOrEqual(note.frame.minY, toggle.frame.maxY - 2, "note sits directly under the toggle")

        flipToggle(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertTrue(note.exists, "note remains visible when toggle is ON")
        let lead = app.buttons["prepare.lead"]
        for _ in 0..<4 where !(lead.waitForExistence(timeout: 1) && lead.isHittable) { form.swipeUp(velocity: .slow) }
        XCTAssertTrue(lead.waitForExistence(timeout: 3), "How early picker appears below note")
    }

    // MARK: 3. Duo / Caregiver Sync & Bottle Log Clearing Prediction

    @MainActor func testDuoCaregiverSyncedPrefsAndHomeBottleLogClearsPrediction() {
        // Caregiver already opted in on server (30 min) in a 2-baby family: Settings reflects server state immediately.
        let app = launchApp(extra: [
            "LULL_FAMILY": "caregiver",
            "LULL_BABIES": "2",
            "LULL_FEED_PREDICTIONS": "1",
            "LULL_BOTTLE_HISTORY": "3",
            "LULL_FEED_PREP_ENABLED": "1",
            "LULL_FEED_PREP_LEAD": "30",
        ])

        let ghosts = app.descendants(matching: .any).matching(identifier: "ring.predicted")
        XCTAssertTrue(ghosts.firstMatch.waitForExistence(timeout: 10), "predicted bottle visible on Home")
        let initialGhosts = ghosts.count
        XCTAssertGreaterThanOrEqual(initialGhosts, 1)

        // Check Settings → Notifications synced Caregiver's own ON + 30 min + multi-baby note.
        let toggle = openNotifications(app)
        XCTAssertTrue(app.waitUntil(timeout: 5) { (toggle.value as? String) == "1" }, "server-synced ON state loaded")
        let note = app.staticTexts["prepare.allBabiesNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 3))
        XCTAssertEqual(note.label, "Covers all your babies.")
        let lead = app.buttons["prepare.lead"]
        let form = scrollForm(app)
        for _ in 0..<4 where !(lead.waitForExistence(timeout: 1) && lead.isHittable) { form.swipeUp(velocity: .slow) }
        XCTAssertTrue(lead.waitForExistence(timeout: 3))
        XCTAssertTrue(lead.label.contains("30 min"), "server-synced 30 min lead loaded: \(lead.label)")

        // Return Home and log the predicted bottle -> clears prediction on the ring.
        tap(app, "tab.home")
        XCTAssertTrue(ghosts.firstMatch.waitForExistence(timeout: 8))
        ghosts.element(boundBy: 0).tap()
        tap(app, "predictedFeed.log")
        XCTAssertTrue(el(app, "card.feed").waitForExistence(timeout: 5))
        tap(app, "bottle.save")
        XCTAssertTrue(el(app, "card.feed").waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.waitUntil(timeout: 5) { ghosts.count < initialGhosts }, "logging the bottle clears its prediction")
    }

    // MARK: 4. Visual Critique Shots (LULL_SHOT_DIR)

    @MainActor func testShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        func shot(_ app: XCUIApplication, _ name: String) {
            sleep(1)
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }

        // Scroll Notifications clearly above the floating tab bar so the toggle, note (when 2+ babies), and How early picker are unobstructed.
        func frameNotificationsClearly(_ app: XCUIApplication, toggle: XCUIElement) {
            let form = scrollForm(app)
            let window = app.windows.firstMatch.frame
            let lead = app.buttons["prepare.lead"]
            let tabBar = app.buttons["tab.settings"]
            let safeBottom = (tabBar.exists && !tabBar.frame.isEmpty) ? tabBar.frame.minY - 16 : window.maxY - 96
            for _ in 0..<8 {
                let toggleLow = toggle.exists && toggle.frame.maxY > window.height * 0.62
                let leadHidden = !lead.exists || lead.frame.maxY > safeBottom
                if !toggleLow && !leadHidden { break }
                form.swipeUp(velocity: .slow)
            }
        }

        // 1. Single-baby Settings → Notifications, toggle ON
        var app = launchApp(extra: ["LULL_SHEET": "settings", "LULL_FEED_PREP_ENABLED": "1", "LULL_SCREENSHOT": "1"])
        var toggle = openNotifications(app)
        XCTAssertTrue(app.waitUntil(timeout: 5) { (toggle.value as? String) == "1" })
        frameNotificationsClearly(app, toggle: toggle)
        XCTAssertTrue(app.buttons["prepare.lead"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["prepare.allBabiesNote"].exists)
        shot(app, "1-single-baby-toggle-on")
        app.terminate()

        // 2. Multi-baby Settings → Notifications, toggle ON showing "Covers all your babies."
        app = launchApp(extra: ["LULL_SHEET": "settings", "LULL_BABIES": "2", "LULL_FEED_PREP_ENABLED": "1", "LULL_SCREENSHOT": "1"])
        toggle = openNotifications(app)
        XCTAssertTrue(app.waitUntil(timeout: 5) { (toggle.value as? String) == "1" })
        frameNotificationsClearly(app, toggle: toggle)
        XCTAssertTrue(app.staticTexts["prepare.allBabiesNote"].waitForExistence(timeout: 3))
        shot(app, "2-multi-baby-toggle-on")
        app.terminate()

        // 3. Multi-baby Caregiver Settings → Notifications, toggle ON (30 min)
        app = launchApp(extra: [
            "LULL_SHEET": "settings",
            "LULL_BABIES": "2",
            "LULL_FAMILY": "caregiver",
            "LULL_FEED_PREP_ENABLED": "1",
            "LULL_FEED_PREP_LEAD": "30",
            "LULL_SCREENSHOT": "1",
        ])
        toggle = openNotifications(app)
        XCTAssertTrue(app.waitUntil(timeout: 5) { (toggle.value as? String) == "1" })
        frameNotificationsClearly(app, toggle: toggle)
        XCTAssertTrue(app.staticTexts["prepare.allBabiesNote"].waitForExistence(timeout: 3))
        shot(app, "3-multi-baby-caregiver")
        app.terminate()

        // 4. AX5 multi-baby Settings → Notifications: verify zero clipping/truncation
        app = launchApp(
            extra: ["LULL_SHEET": "settings", "LULL_BABIES": "2", "LULL_FEED_PREP_ENABLED": "1", "LULL_SCREENSHOT": "1"],
            size: "UICTContentSizeCategoryAccessibilityXXXL"
        )
        toggle = openNotifications(app)
        let axNote = app.staticTexts["prepare.allBabiesNote"]
        let form = scrollForm(app)
        for _ in 0..<5 where !(axNote.exists && axNote.isHittable) { form.swipeUp(velocity: .slow) }
        XCTAssertTrue(axNote.waitForExistence(timeout: 5), "AX5 all-babies note visible")
        let window = app.windows.firstMatch.frame
        XCTAssertFalse(axNote.frame.isEmpty, "AX5 note has non-empty frame")
        XCTAssertGreaterThanOrEqual(axNote.frame.minX, window.minX - 1, "AX5 note not clipped on left")
        XCTAssertLessThanOrEqual(axNote.frame.maxX, window.maxX + 1, "AX5 note not clipped on right")
        shot(app, "4-multi-baby-ax5")
        app.terminate()
    }
}
