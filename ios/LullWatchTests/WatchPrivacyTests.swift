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

    /// LUL-31: the file carries each baby's id and name for the face editor's picker only; never a birth date, an event, a note, chat or a token.
    @MainActor func testStoreWritesOnlyTheAllowlistedComplicationPayload() throws {
        let dir = Fixture.tempDir()
        var s = Fixture.snapshot(babies: [Fixture.baby(Fixture.baby1, "Arden")])
        let open = Fixture.sleep(open: true)
        s.events[Fixture.baby1] = [open]
        let store = Fixture.store(snapshot: s, dir: dir)
        store.publishComplication()
        let file = try XCTUnwrap(store.complication.fileURL)
        let data = try Data(contentsOf: file)
        XCTAssertTrue(ComplicationStore.hasOnlyAllowedKeys(data))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8)).lowercased()
        for banned in ["2026-05-12", "birthdate", open.id.lowercased(), "crib", "location", "events", "payload", "chat", "openrouter", "lull_dt_", "token", "sk-or-", "pronoun"] {
            XCTAssertFalse(text.contains(banned), banned)
        }
        let c = try XCTUnwrap(store.complication.load())
        XCTAssertEqual(c.phaseLabel, "Asleep"); XCTAssertEqual(c.phaseIcon, "moon.zzz.fill"); XCTAssertNotNil(c.targetDate)
        XCTAssertTrue(ProtectedFile.isExcludedFromBackup(file))
    }

    private func widgetSource() throws -> String {
        try String(contentsOfFile: #filePath.replacingOccurrences(of: "LullWatchTests/WatchPrivacyTests.swift", with: "LullWatchWidgets/LullWatchWidgets.swift"), encoding: .utf8)
    }

    /// Structural name isolation: the entry a complication draws has no name to draw.
    func testComplicationEntryHasNoBabyName() throws {
        let src = try widgetSource()
        let start = try XCTUnwrap(src.range(of: "struct LullComplicationEntry: TimelineEntry {"))
        let body = String(src[start.upperBound...].prefix { $0 != "}" })
        let fields = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("let ") || $0.hasPrefix("var ") }
        XCTAssertEqual(fields, ["let date: Date", "let snapshot: ComplicationSnapshot?", "let resolvedBabyId: String?"])
        XCTAssertFalse(src.contains("babyName"))
    }

    func testComplicationViewIsNameFreeForVoiceOverAndPrivateWhenRedacted() throws {
        let src = try widgetSource()
        XCTAssertTrue(src.contains(".accessibilityLabel(Text(ComplicationAccessibility.label(snapshot)))"))
        XCTAssertEqual(src.components(separatedBy: ".privacySensitive()").count - 1, 4,
                       "all timer texts (live, always-on minutes, hours and minutes, and LUL-70's elapsed time)")
        XCTAssertEqual(ComplicationAccessibility.label(nil), "Lull")
        let face = ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: Fixture.now, phaseLabel: "Asleep", updatedAt: Fixture.now)
        XCTAssertEqual(ComplicationAccessibility.label(face), "Lull, Asleep")
        let entry = ComplicationBabyEntry(id: Fixture.baby1, name: "Arden", snapshot: face)
        XCTAssertFalse(ComplicationAccessibility.label(entry.snapshot).contains("Arden"))
        XCTAssertFalse(Mirror(reflecting: entry.snapshot).children.contains { $0.label == "name" || $0.label == "id" })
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
