import XCTest

/// Caregivers: the owner's list and invite, the caregiver's view, and joining a family by a link or a pasted code.
final class CaregiverUITests: XCTestCase {
    @MainActor func launch(_ extra: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LULL_MOCK": "1", "LULL_NOW": "2026-12-08T14:10"].merging(extra) { $1 }
        app.launch()
        return app
    }
    @MainActor func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor func tap(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        XCTAssertTrue(e.waitForExistence(timeout: 8), "\(id) not found")
        e.tap()
    }
    /// Scrolls the Settings list until the element shows.
    @MainActor func scrollTo(_ app: XCUIApplication, _ id: String) {
        let e = el(app, id)
        for _ in 0..<8 where !(e.exists && e.isHittable) { app.swipeUp() }
        XCTAssertTrue(e.exists, "\(id) not found")
    }
    @MainActor func openSettings(_ extra: [String: String]) -> XCUIApplication {
        let app = launch(["LULL_SHEET": "settings"].merging(extra) { $1 })
        XCTAssertTrue(el(app, "settingsSection.babies").waitForExistence(timeout: 10), "Settings")
        return app
    }
    @MainActor func link(_ token: String) -> String { "https://lull.family/join/\(token)" }

    // MARK: The family in Settings

    @MainActor func testAnOwnerSeesTheMembersAndCanInvite() throws {
        let app = openSettings(["LULL_FAMILY": "sam"])
        scrollTo(app, "addCaregiver")
        XCTAssertTrue(app.staticTexts["Sam"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'manageMember.'")).firstMatch.exists, "owners manage members")
        tap(app, "addCaregiver")
        XCTAssertTrue(el(app, "caregiverQR").waitForExistence(timeout: 8))
        XCTAssertTrue(el(app, "caregiverExpiry").label.contains("Expires"), el(app, "caregiverExpiry").label)
        XCTAssertTrue(el(app, "shareInvite").exists)
        tap(app, "closeAddCaregiver")
        scrollTo(app, "pendingInvite")
        XCTAssertTrue(el(app, "cancelInvite").exists)
    }

    @MainActor func testACaregiverHasNoOwnerControls() throws {
        let app = openSettings(["LULL_FAMILY": "caregiver"])
        scrollTo(app, "leaveFamily")
        XCTAssertFalse(el(app, "addCaregiver").exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'removeMember.' OR identifier BEGINSWITH 'manageMember.'")).firstMatch.exists)
    }

    /// The key, the model and reasoning, adding and removing a baby are the owner's (#190): a caregiver sees them read-only, and who can.
    @MainActor func testACaregiverSeesTheModelAndKeyReadOnly() throws {
        let app = openSettings(["LULL_FAMILY": "caregiver"])
        XCTAssertFalse(el(app, "addBaby").exists, "no Add baby")
        XCTAssertEqual(el(app, "babiesFootnote").label, "Only Jordan can add or remove a baby.")
        scrollTo(app, "ownerNote")
        XCTAssertEqual(el(app, "ownerNote").label, "Only Jordan can change this.")
        XCTAssertTrue(el(app, "modelReadOnly").exists)
        XCTAssertFalse(el(app, "modelPicker").exists, "the model is not a picker")
        XCTAssertFalse(el(app, "reasoning").exists, "reasoning is not a control")
        XCTAssertTrue(el(app, "reasoningReadOnly").exists)
        XCTAssertTrue(el(app, "reasoningReadOnly").label.contains("Medium"), el(app, "reasoningReadOnly").label)
        tap(app, "keyRow")
        XCTAssertTrue(el(app, "keyOwnerNote").waitForExistence(timeout: 8))
        XCTAssertFalse(el(app, "keyCardOpen").exists, "no Change key")
        XCTAssertTrue(el(app, "debugLink").exists, "Debug stays")
        app.terminate()
        let owner = openSettings(["LULL_FAMILY": "sam"])
        XCTAssertTrue(el(owner, "addBaby").exists)
        scrollTo(owner, "modelPicker")
        XCTAssertFalse(el(owner, "ownerNote").exists)
    }

    /// Dark shots of Settings as a caregiver (run with LULL_SHOT_DIR and the simulator in dark mode).
    @MainActor func testCaregiverSettingsShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ app: XCUIApplication, _ name: String) { sleep(1); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        let app = openSettings(["LULL_FAMILY": "caregiver"])
        shot(app, "c1-babies")
        // a short drag: the model section and its note above the tab bar
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertTrue(el(app, "ownerNote").exists); shot(app, "c2-model-key")
        tap(app, "keyRow"); XCTAssertTrue(el(app, "keyOwnerNote").waitForExistence(timeout: 8)); shot(app, "c3-key-page")
    }

    @MainActor func testTheLastOwnerCannotLeaveWithoutHandingOver() throws {
        let app = openSettings(["LULL_FAMILY": "sam"])
        scrollTo(app, "leaveFamily")
        tap(app, "leaveFamily")
        tap(app, "confirmLeaveFamily")
        XCTAssertTrue(el(app, "makeOwnerThenLeave").waitForExistence(timeout: 8), "offers to make Sam owner")
    }

    // MARK: Joining

    @MainActor func testALinkOpensTheInviteAndJoiningSkipsOnboarding() throws {
        let app = launch(["LULL_ONBOARDING": "1", "LULL_INVITE": "Jordan:Theo,Mia", "LULL_OPEN_URL": link("mocktoken")])
        XCTAssertTrue(el(app, "joinHeadline").waitForExistence(timeout: 10))
        XCTAssertTrue(el(app, "joinHeadline").label.contains("Jordan"))
        let babies = el(app, "joinBabies")
        XCTAssertTrue(babies.exists)
        XCTAssertTrue(babies.label.contains("Theo") && babies.label.contains("Mia"))
        tap(app, "joinMockSignIn")
        let name = app.textFields["joinNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), "the Your name step")
        XCTAssertFalse(app.textFields["babyName"].exists, "no onboarding for someone who joins")
        name.tap(); name.typeText("Sam")
        tap(app, "joinNameContinue")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 10), "Home")
        XCTAssertFalse(app.textFields["babyName"].exists)
    }

    @MainActor func testAPastedLinkFromTheSignInScreen() throws {
        let app = launch(["LULL_ONBOARDING": "1", "LULL_INVITE": "Jordan:Theo"])
        tap(app, "joinFamily")
        XCTAssertTrue(el(app, "joinScanner").waitForExistence(timeout: 8))
        let field = app.textFields["joinLinkField"]
        field.tap(); field.typeText("hello")
        tap(app, "joinLinkGo")
        XCTAssertTrue(el(app, "joinScanError").waitForExistence(timeout: 5))
        field.tap(); field.clearAndType(link("mocktoken"))
        tap(app, "joinLinkGo")
        XCTAssertTrue(el(app, "joinHeadline").waitForExistence(timeout: 8))
        tap(app, "closeJoin")
        XCTAssertTrue(el(app, "mockSignIn").waitForExistence(timeout: 5), "back at the sign-in")
    }

    @MainActor func testSomeoneWithDataIsAskedBeforeLeavingTheirFamily() throws {
        let app = launch(["LULL_INVITE": "Jordan:Theo,Mia", "LULL_OPEN_URL": link("mocktoken")])
        XCTAssertTrue(el(app, "joinConfirm").waitForExistence(timeout: 10))
        tap(app, "joinConfirm")
        XCTAssertTrue(el(app, "joinLeaveTitle").waitForExistence(timeout: 8))
        tap(app, "joinStay")
        XCTAssertTrue(el(app, "joinLeaveTitle").waitForNonExistence(timeout: 2))
    }

    @MainActor func testLeavingAndJoiningThenTheFamilyShowsInSettings() throws {
        let app = launch(["LULL_INVITE": "Jordan:Theo,Mia", "LULL_OPEN_URL": link("mocktoken")])
        tap(app, "joinConfirm")
        tap(app, "joinLeaveConfirm")
        let name = app.textFields["joinNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        tap(app, "joinNameSkip")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 10))
        tap(app, "tab.settings")
        scrollTo(app, "leaveFamily")
        XCTAssertTrue(app.staticTexts["Jordan"].exists)
    }

    @MainActor func testAnInvalidLinkSaysSo() throws {
        let app = launch(["LULL_OPEN_URL": link("nope")])
        XCTAssertTrue(el(app, "joinError").waitForExistence(timeout: 10))
        XCTAssertTrue(el(app, "joinError").label.contains("not valid"))
        tap(app, "closeJoin")
        XCTAssertTrue(app.buttons["btn.asleep"].waitForExistence(timeout: 5))
    }
}

extension CaregiverUITests {
    /// Screenshots for the pull request (LULL_SHOT_DIR=/path); skipped otherwise.
    @MainActor func testShots() throws {
        let shotDir = ProcessInfo.processInfo.environment["LULL_SHOT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        try XCTSkipIf(shotDir == nil, "LULL_SHOT_DIR not set")
        let dir = shotDir!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .portrait }
        func shot(_ app: XCUIApplication, _ name: String) { sleep(1); try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        var app = openSettings(["LULL_FAMILY": "sam"])
        scrollTo(app, "addCaregiver"); shot(app, "1-owner-caregivers")
        tap(app, "addCaregiver"); XCTAssertTrue(el(app, "caregiverQR").waitForExistence(timeout: 8)); shot(app, "2-add-a-caregiver")
        app.terminate()
        app = openSettings(["LULL_FAMILY": "caregiver"])
        scrollTo(app, "leaveFamily"); shot(app, "3-caregiver-view")
        app.terminate()
        app = launch(["LULL_ONBOARDING": "1", "LULL_INVITE": "Jordan:Theo,Mia"])
        tap(app, "joinFamily"); XCTAssertTrue(el(app, "joinScanner").waitForExistence(timeout: 8)); shot(app, "4-scanner")
        let field = app.textFields["joinLinkField"]; field.tap(); field.typeText(link("mocktoken")); tap(app, "joinLinkGo")
        XCTAssertTrue(el(app, "joinHeadline").waitForExistence(timeout: 8)); shot(app, "5-join-confirmation")
        tap(app, "joinMockSignIn")
        XCTAssertTrue(app.textFields["joinNameField"].waitForExistence(timeout: 10)); shot(app, "6-your-name")
        app.terminate()
        app = launch(["LULL_INVITE": "Jordan:Theo,Mia", "LULL_OPEN_URL": link("mocktoken")])
        tap(app, "joinConfirm"); XCTAssertTrue(el(app, "joinLeaveTitle").waitForExistence(timeout: 8)); shot(app, "7-leave-question")
        app.terminate()
        app = launch(["LULL_FAMILY": "sam-later"])
        XCTAssertTrue(el(app, "joinNotice").waitForExistence(timeout: 15)); shot(app, "8-sam-joined-banner")
    }
}

extension XCUIElement {
    func clearAndType(_ text: String) {
        guard let current = value as? String, !current.isEmpty else { typeText(text); return }
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count)); typeText(text)
    }
}
