import XCTest
import UserNotifications
@testable import Lull

/// Night mode is gone: every backup alert is as in the daytime, and the old settings are cleaned out.
@MainActor final class NightModeRemovedTests: XCTestCase {
    var utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    func at(_ h: Int, _ m: Int = 0) -> Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: h, minute: m))! }

    func plan() -> PlanDTO {
        func row(_ id: String, _ kind: String, _ likely: Date, _ g: Gradient?) -> PlanRow {
            PlanRow(id: id, kind: kind, earliest: likely, likely: likely, latest: likely, gradient: g)
        }
        let night = Gradient(mustDownBy: at(21), shouldWakeBy: at(22), mustWakeBy: at(23))
        return PlanDTO(rows: [row("bed", "bedtime", at(20), night), row("df", "dream_feed", at(22, 30), nil)], createdAt: at(11))
    }

    func testAtNightEveryBackupAlertIsAsInTheDaytime() {
        let n = LocalNudges(); n.calendar = utc
        let r = Dictionary(uniqueKeysWithValues: n.requests(plan: plan(), events: [], now: at(12)).map { ($0.identifier, $0) })
        for id in ["local.bed.down", "local.bed.should", "local.bed.must", "local.df.dream"] {
            let c = r[id]?.content
            XCTAssertNotNil(c, "\(id) is scheduled at night too")
            XCTAssertEqual(c?.interruptionLevel, .active, id)
            XCTAssertNotNil(c?.sound, "\(id) has its sound: nothing is quieted at night")
        }
    }

    func testTheOldNightSettingsAreRemoved() {
        let d = UserDefaults(suiteName: "lull.test.legacy.\(UUID().uuidString)")!
        d.set(true, forKey: "nightModeFocus"); d.set("on", forKey: "nightModeOverride"); d.set(true, forKey: "nightMode")
        d.set("keep", forKey: "other")
        LegacyDefaults.removeNightMode(d)
        for k in ["nightModeFocus", "nightModeOverride", "nightMode"] { XCTAssertNil(d.object(forKey: k), k) }
        XCTAssertEqual(d.string(forKey: "other"), "keep", "only the night keys go")
    }

    func testTheAppNeverUsesTimeSensitiveAlerts() throws {
        let root = #filePath.replacingOccurrences(of: "LullTests/NightModeRemovedTests.swift", with: "")
        let plist = try XCTUnwrap(NSDictionary(contentsOfFile: root + "Lull/Resources/Lull.entitlements"))
        XCTAssertNil(plist["com.apple.developer.usernotifications.time-sensitive"], "parents allow Lull in the Focus themselves")
        let source = try String(contentsOfFile: root + "Lull/Notifications/Notifications.swift", encoding: .utf8)
        XCTAssertFalse(source.contains(".timeSensitive"), "no time-sensitive level and no time-sensitive authorization")
    }
}
