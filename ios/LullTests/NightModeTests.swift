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
        NightMode.systemFilter = NightMode.defaultSystemFilter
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

    // MARK: The system's own answer corrects a missed call

    func testTheSystemAnswerIsReadAndStored() async {
        NightMode.setFocus(true) // the call that turned it off was missed
        NightMode.systemFilter = { false }
        await NightMode.syncFromSystem()
        XCTAssertFalse(NightMode.focusIsOn)
        NightMode.systemFilter = { true }
        await NightMode.syncFromSystem()
        XCTAssertTrue(NightMode.focusIsOn)
    }

    func testAnUnreadableSystemAnswerChangesNothing() async {
        NightMode.setFocus(true)
        NightMode.systemFilter = { throw URLError(.unknown) }
        await NightMode.syncFromSystem()
        XCTAssertTrue(NightMode.focusIsOn)
        NightMode.systemFilter = { nil }
        await NightMode.syncFromSystem()
        XCTAssertTrue(NightMode.focusIsOn)
    }

    func testSyncingAnnouncesOnlyARealChange() async {
        NightMode.setFocus(true)
        var count = 0
        let token = NotificationCenter.default.addObserver(forName: NightMode.didChange, object: nil, queue: nil) { _ in count += 1 }
        NightMode.systemFilter = { true }
        await NightMode.syncFromSystem()
        XCTAssertEqual(count, 0, "nothing changed: no re-plan")
        NightMode.systemFilter = { false }
        await NightMode.syncFromSystem()
        XCTAssertEqual(count, 1)
        NotificationCenter.default.removeObserver(token)
    }

    // MARK: The Settings row follows a change

    func testTheNowRowFollowsAChange() {
        let state = NightModeState()
        XCTAssertFalse(state.isOn)
        NightMode.setFocus(true)
        XCTAssertTrue(state.isOn, "no need to reopen Settings")
        NightMode.override = .off
        XCTAssertFalse(state.isOn)
    }

    func testOnePickerChangeAnnouncesOnce() {
        var count = 0
        let token = NotificationCenter.default.addObserver(forName: NightMode.didChange, object: nil, queue: nil) { _ in count += 1 }
        NightMode.override = .on
        XCTAssertEqual(count, 1)
        NotificationCenter.default.removeObserver(token)
    }

    // MARK: At night the alerts that must be seen break through the Focus

    var utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func at(_ h: Int, _ m: Int = 0) -> Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }

    func nightPlan() -> PlanDTO {
        func row(_ id: String, _ kind: String, _ likely: Date, _ g: Gradient?) -> PlanRow {
            PlanRow(id: id, kind: kind, earliest: likely, likely: likely, latest: likely, gradient: g)
        }
        let day = Gradient(mustDownBy: at(14))
        let night = Gradient(mustDownBy: at(21), shouldWakeBy: at(22), mustWakeBy: at(23))
        return PlanDTO(rows: [row("nap", "nap", at(13), day), row("bed", "bedtime", at(20), night), row("df", "dream_feed", at(22, 30), nil)],
                       createdAt: at(11))
    }

    func requestsByID(night: Bool) -> [String: UNNotificationRequest] {
        let n = LocalNudges()
        n.calendar = utc
        n.nightModeEnabled = { night }
        return Dictionary(uniqueKeysWithValues: n.requests(plan: nightPlan(), events: [], now: at(12)).map { ($0.identifier, $0) })
    }

    func testAtNightMustActAlertsAndTheDreamFeedAreActiveAndQuiet() {
        let r = requestsByID(night: true)
        for id in ["local.bed.down", "local.bed.must", "local.df.dream"] {
            let c = r[id]?.content
            XCTAssertEqual(c?.interruptionLevel, .active, "\(id): active, so it comes through when Lull is allowed in the Focus")
            XCTAssertNil(c?.sound, "\(id): quiet")
        }
        XCTAssertNil(r["local.bed.should"], "an alert that only asks for attention waits at night")
    }

    func testByDayNothingChanges() {
        let r = requestsByID(night: false)
        XCTAssertEqual(r["local.nap.down"]?.content.interruptionLevel, .active)
        XCTAssertNotNil(r["local.nap.down"]?.content.sound)
        XCTAssertEqual(r["local.bed.should"]?.content.interruptionLevel, .active)
        XCTAssertEqual(r["local.df.dream"]?.content.interruptionLevel, .active)
        // and a must-act alert in the daytime with night mode on stays loud
        let day = requestsByID(night: true)
        XCTAssertEqual(day["local.nap.down"]?.content.interruptionLevel, .active)
        XCTAssertNotNil(day["local.nap.down"]?.content.sound)
    }

    func testTheAppNeverUsesTimeSensitiveAlerts() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/NightModeTests.swift", with: "")
        let plist = try XCTUnwrap(NSDictionary(contentsOfFile: root + "Lull/Resources/Lull.entitlements"))
        XCTAssertNil(plist["com.apple.developer.usernotifications.time-sensitive"], "parents allow Lull in the Focus themselves")
        let source = try String(contentsOfFile: root + "Lull/Notifications/Notifications.swift", encoding: .utf8)
        XCTAssertFalse(source.contains(".timeSensitive"), "no time-sensitive level and no time-sensitive authorization")
    }

    func testSettingsTellsHowToGetAlertsDuringSleepFocus() {
        XCTAssertEqual(SettingsModel.focusAlertsNote, "To get Lull's alerts during Sleep Focus, allow Lull in Settings → Focus → Sleep → Apps.")
    }
}
