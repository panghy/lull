import XCTest

/// LUL-179: UI verification for `Settings → About` (`Email Support` and `Version` rows) on iPhone and iPad.
final class Lul179SettingsAboutUITests: LullUITestCase {
    @MainActor private func openAboutSection(_ app: XCUIApplication) {
        tap(app, "tab.settings")
        if UIDevice.current.userInterfaceIdiom == .pad {
            let accountPart = app.buttons["settingsPart.account"]
            if accountPart.waitForExistence(timeout: 5) {
                accountPart.tap()
                XCTAssertTrue(app.buttons["signOut"].waitForExistence(timeout: 5), "Account & About detail opened")
            } else {
                XCTAssertTrue(settingsOpened(app), "Settings opened")
            }
        } else {
            XCTAssertTrue(settingsOpened(app), "Settings opened")
        }

        let versionRow = app.descendants(matching: .any)["about.version"].firstMatch
        let scrollTarget: XCUIElement = {
            let collection = app.collectionViews["settingsForm"].firstMatch
            if collection.exists { return collection }
            let scroll = app.scrollViews["settingsForm"].firstMatch
            if scroll.exists { return scroll }
            return app
        }()

        for _ in 0..<16 where !(versionRow.exists && versionRow.isHittable) {
            scrollTarget.swipeUp()
        }
        if !app.staticTexts["settings.nonMedicalDisclosure"].exists {
            scrollTarget.swipeUp()
        }
    }

    @MainActor func testAboutSectionShowsEmailSupportAndVersionOnPhoneAndPad() {
        let app = launch()
        openAboutSection(app)

        let privacy = app.descendants(matching: .any)["about.privacy"].firstMatch
        let terms = app.descendants(matching: .any)["about.terms"].firstMatch
        let support = app.descendants(matching: .any)["about.support"].firstMatch
        let emailSupport = app.buttons["about.emailSupport"].firstMatch
        let rateLull = app.descendants(matching: .any)["about.rateLull"].firstMatch
        let version = app.buttons["about.version"].firstMatch
        let disclosure = app.staticTexts["settings.nonMedicalDisclosure"].firstMatch

        XCTAssertTrue(privacy.waitForExistence(timeout: 5), "Privacy Policy row kept")
        XCTAssertTrue(terms.exists, "Terms of Use row kept")
        XCTAssertTrue(support.exists, "Support row kept")
        XCTAssertTrue(emailSupport.waitForExistence(timeout: 5), "Email Support row exists")
        XCTAssertTrue(emailSupport.isHittable, "Email Support row is hittable")
        XCTAssertEqual(emailSupport.label, "Email Support")
        XCTAssertTrue(rateLull.exists, "Rate Lull row kept")
        XCTAssertTrue(version.waitForExistence(timeout: 5), "Version row exists")
        XCTAssertTrue(version.isHittable, "Version row is hittable")
        XCTAssertTrue(disclosure.exists, "Non-medical disclosure footer kept")

        // Ordering: Support -> Email Support -> Rate Lull -> Version -> non-medical disclosure
        XCTAssertGreaterThanOrEqual(emailSupport.frame.minY, support.frame.maxY - 1, "Email Support sits after Support")
        XCTAssertGreaterThanOrEqual(rateLull.frame.minY, emailSupport.frame.maxY - 1, "Email Support sits before Rate Lull")
        XCTAssertGreaterThanOrEqual(version.frame.minY, rateLull.frame.maxY - 1, "Version sits after Rate Lull")
        XCTAssertLessThanOrEqual(version.frame.maxY, disclosure.frame.minY + 1, "Version sits above footer")

        // P&D locked VoiceOver label on Version row ("Version <shortVersion>, build <build>" or "Version <shortVersion>")
        XCTAssertTrue(
            version.label.hasPrefix("Version "),
            "Version row VoiceOver label must begin with 'Version ', got: \(version.label)"
        )

        // Tapping Version copies to clipboard and briefly shows confirmation without leaving Settings.
        version.tap()
        XCTAssertTrue(version.exists, "Version row remains on screen after tap-to-copy")
        XCTAssertTrue(emailSupport.exists, "Settings About remains open after tapping Version")
    }

    @MainActor func testAboutSectionAccessibleInIPadLandscapeSplit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad-only split view verification")
        defer { XCUIDevice.shared.orientation = .portrait }

        let app = launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.waitForOrientation(landscape: true), "iPad rotated to landscape")
        openAboutSection(app)

        let accountPart = app.buttons["settingsPart.account"]
        let emailSupport = app.buttons["about.emailSupport"].firstMatch
        let version = app.buttons["about.version"].firstMatch

        XCTAssertTrue(accountPart.exists, "iPad split sidebar visible")
        XCTAssertTrue(emailSupport.waitForExistence(timeout: 5) && emailSupport.isHittable, "Email Support reachable in iPad split detail")
        XCTAssertTrue(version.waitForExistence(timeout: 5) && version.isHittable, "Version reachable in iPad split detail")
        XCTAssertGreaterThan(emailSupport.frame.minX, accountPart.frame.maxX - 1, "Email Support renders in right detail pane")
        XCTAssertGreaterThan(version.frame.minX, accountPart.frame.maxX - 1, "Version renders in right detail pane")
    }
}
