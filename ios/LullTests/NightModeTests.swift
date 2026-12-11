import XCTest
import AppIntents
@testable import Lull

/// Night mode follows the Sleep Focus through a Focus Filter, with a manual override in Settings.
@MainActor final class NightModeTests: XCTestCase {
    var suite: String!
    var defaults: UserDefaults!
    var saved: UserDefaults!

    override func setUp() {
        suite = "lull.night.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        saved = NightMode.defaults
        NightMode.defaults = defaults
    }
    override func tearDown() {
        NightMode.defaults = saved
        defaults.removePersistentDomain(forName: suite)
    }

    func testOffByDefault() {
        XCTAssertFalse(NightMode.isOn)
        XCTAssertEqual(NightMode.override, .auto)
        XCTAssertFalse(NightMode.focusIsOn)
    }

    func testAutoFollowsTheFocus() {
        NightMode.setFocus(true)
        XCTAssertTrue(NightMode.isOn)
        NightMode.setFocus(false)
        XCTAssertFalse(NightMode.isOn)
    }

    func testTheOverrideWins() {
        NightMode.setFocus(true)
        NightMode.override = .off
        XCTAssertFalse(NightMode.isOn, "off wins over the Focus")
        NightMode.setFocus(false)
        NightMode.override = .on
        XCTAssertTrue(NightMode.isOn, "on wins over no Focus")
        NightMode.override = .auto
        XCTAssertFalse(NightMode.isOn)
    }

    func testTheFocusFilterSetsTheModeWhenItRuns() async throws {
        var intent = LullNightModeFilter()
        intent.nightMode = true
        _ = try await intent.perform()
        XCTAssertTrue(NightMode.focusIsOn)
        XCTAssertTrue(NightMode.isOn)
    }

    func testTheFilterRunningWithItsDefaultTurnsItOff() async throws {
        NightMode.setFocus(true)
        // When the Focus ends, the system runs the filter with its parameters at their defaults.
        let intent = LullNightModeFilter()
        XCTAssertFalse(intent.nightMode, "the default is off")
        _ = try await intent.perform()
        XCTAssertFalse(NightMode.focusIsOn)
    }

    func testTheOverrideStillWinsWhenTheFilterRuns() async throws {
        NightMode.override = .off
        var intent = LullNightModeFilter()
        intent.nightMode = true
        _ = try await intent.perform()
        XCTAssertTrue(NightMode.focusIsOn, "the Focus is remembered")
        XCTAssertFalse(NightMode.isOn, "but the parent's override wins")
    }

    func testTheStateSurvivesARelaunch() {
        NightMode.setFocus(true)
        NightMode.override = .auto
        // a relaunch reads the same defaults again
        let again = UserDefaults(suiteName: suite)!
        XCTAssertTrue(again.bool(forKey: NightMode.focusKey))
        NightMode.defaults = again
        XCTAssertTrue(NightMode.isOn)
        NightMode.override = .off
        NightMode.defaults = UserDefaults(suiteName: suite)!
        XCTAssertEqual(NightMode.override, .off)
    }

    func testTheOldSwitchBecomesAnOverride() {
        defaults.set(true, forKey: "nightMode") // the build before this one had a plain switch
        XCTAssertEqual(NightMode.override, .on)
        XCTAssertTrue(NightMode.isOn)
        defaults.set(false, forKey: "nightMode")
        XCTAssertEqual(NightMode.override, .auto, "off was the default: nothing to keep")
        NightMode.override = .off
        defaults.set(true, forKey: "nightMode")
        XCTAssertEqual(NightMode.override, .off, "a choice made now beats the old switch")
    }

    func testTheBackupAlertsUseTheEffectiveMode() {
        let nudges = LocalNudges()
        XCTAssertFalse(nudges.nightModeEnabled())
        NightMode.setFocus(true)
        XCTAssertTrue(nudges.nightModeEnabled())
        NightMode.override = .off
        XCTAssertFalse(nudges.nightModeEnabled())
    }

    func testAChangeIsAnnounced() async {
        let exp = expectation(description: "changed")
        exp.assertForOverFulfill = false
        let token = NotificationCenter.default.addObserver(forName: NightMode.didChange, object: nil, queue: .main) { _ in exp.fulfill() }
        NightMode.setFocus(true)
        await fulfillment(of: [exp], timeout: 2)
        NotificationCenter.default.removeObserver(token)
    }

    func testTheFilterIsDescribedForTheFocusSettings() {
        XCTAssertEqual(String(localized: LullNightModeFilter.title), "Lull night mode")
        var on = LullNightModeFilter(); on.nightMode = true
        XCTAssertNotNil(on.displayRepresentation)
    }
}
