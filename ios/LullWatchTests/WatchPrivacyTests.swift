import XCTest
@testable import LullWatch

final class WatchPrivacyTests: XCTestCase {
    func testSnapshotJSONHasNoChatKeysOrTokens() throws {
        var s = Fixture.snapshot()
        s.events[Fixture.baby1] = [Fixture.sleep(open: true)]
        let data = try LullJSON.encoder.encode(s)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let allowed: Set<String> = ["activeBabyId", "babies", "events", "plans", "cursors", "lastMl", "lastMilk", "lastLocation", "timeZone", "updatedAt"]
        XCTAssertTrue(Set(json.keys).isSubset(of: allowed), "unexpected keys: \(Set(json.keys).subtracting(allowed))")
        let text = String(data: data, encoding: .utf8)!.lowercased()
        for banned in ["chat", "openrouter", "apikey", "lull_dt_", "token", "sk-or-"] { XCTAssertFalse(text.contains(banned), banned) }
    }

    func testComplicationPayloadWithoutOptionalFieldsIsTheFourLegacyKeys() throws {
        let c = ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: Fixture.now, phaseLabel: "Asleep", updatedAt: Fixture.now)
        let data = try JSONEncoder().encode(c)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["phaseIcon", "targetDate", "phaseLabel", "updatedAt"])
        XCTAssertTrue(Set(json.keys).isSubset(of: ComplicationSnapshot.allowedKeys))
    }

    @MainActor func testStoreWritesOnlyANamelessComplication() throws {
        let dir = Fixture.tempDir()
        var s = Fixture.snapshot(babies: [Fixture.baby(Fixture.baby1, "Arden")])
        s.events[Fixture.baby1] = [Fixture.sleep(open: true)]
        let store = Fixture.store(snapshot: s, dir: dir)
        store.publishComplication()
        let file = try XCTUnwrap(store.complication.fileURL)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("Arden")); XCTAssertFalse(text.contains(Fixture.baby1)); XCTAssertFalse(text.contains("2026-05-12"))
        let c = try XCTUnwrap(store.complication.load())
        XCTAssertEqual(c.phaseLabel, "Asleep"); XCTAssertEqual(c.phaseIcon, "moon.zzz.fill"); XCTAssertNotNil(c.targetDate)
        XCTAssertTrue(ProtectedFile.isExcludedFromBackup(file))
    }

    func testPrivacyManifestsAreMinimal() throws {
        for url in [Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy")].compactMap({ $0 }) {
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
            XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
            XCTAssertEqual((plist["NSPrivacyTrackingDomains"] as? [Any])?.count, 0)
            let collected = (plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]]) ?? []
            XCTAssertEqual(Set(collected.compactMap { $0["NSPrivacyCollectedDataType"] as? String }),
                           ["NSPrivacyCollectedDataTypeOtherUserContent", "NSPrivacyCollectedDataTypeDeviceID"])
            for c in collected {
                XCTAssertEqual(c["NSPrivacyCollectedDataTypeLinked"] as? Bool, true)
                XCTAssertEqual(c["NSPrivacyCollectedDataTypeTracking"] as? Bool, false)
                XCTAssertEqual(c["NSPrivacyCollectedDataTypePurposes"] as? [String], ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])
            }
            let apis = (plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]]) ?? []
            XCTAssertEqual(apis.compactMap { $0["NSPrivacyAccessedAPIType"] as? String }, ["NSPrivacyAccessedAPICategoryUserDefaults"])
        }
    }
}
