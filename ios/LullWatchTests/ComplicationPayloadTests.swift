import XCTest
@testable import LullWatch

/// LUL-31: the v2 multi-baby payload, its allowlist, the iPhone's push on the Watch side, the standalone app refresh and the per-complication
/// baby picker.
final class ComplicationPayloadTests: XCTestCase {
    let now = Fixture.now
    let a = Fixture.baby1
    let b = Fixture.baby2

    func face(_ label: String = "Asleep", tint: ComplicationTint = .asleep, at offset: TimeInterval = 0) -> ComplicationSnapshot {
        ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: now.addingTimeInterval(-600), phaseLabel: label, updatedAt: now.addingTimeInterval(offset),
                             tint: tint, trackStart: now.addingTimeInterval(-600), trackEnd: now.addingTimeInterval(1200),
                             elapsedSince: now.addingTimeInterval(-600), elapsedWord: "Asleep", babyColorIndex: 1)
    }
    func payload(_ entries: [ComplicationBabyEntry], active: String? = Fixture.baby1, at offset: TimeInterval = 0) -> ComplicationPayload {
        ComplicationPayload(activeBabyId: active, updatedAt: now.addingTimeInterval(offset), babies: entries)
    }
    func two(at offset: TimeInterval = 0) -> ComplicationPayload {
        payload([ComplicationBabyEntry(id: a, name: "Arden", snapshot: face("Nap soon", tint: .cue)),
                 ComplicationBabyEntry(id: b, name: "Mia", snapshot: face())], at: offset)
    }
    func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    func src(_ relative: String) throws -> String {
        let path = #filePath.replacingOccurrences(of: "LullWatchTests/ComplicationPayloadTests.swift", with: relative)
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    // MARK: 1. Store: v2 round trip, legacy v1, validation, wipe

    func testV2MultiBabyPayloadRoundTripsThroughTheStore() throws {
        let store = ComplicationStore(directory: Fixture.tempDir())
        XCTAssertTrue(store.savePayload(two()))
        let back = try XCTUnwrap(store.loadPayload())
        XCTAssertEqual(back, two())
        XCTAssertEqual(back.version, 2)
        XCTAssertEqual(back.babies.map(\.id), [a, b])
        XCTAssertEqual(store.load()?.phaseLabel, "Nap soon", "load() is the active baby's face")
        XCTAssertTrue(ProtectedFile.isExcludedFromBackup(try XCTUnwrap(store.fileURL)))
    }

    func testLegacyV1FileDecodesIntoOneSyntheticActiveEntryBeforeTheFirstRewrite() throws {
        let dir = Fixture.tempDir()
        let store = ComplicationStore(directory: dir)
        let legacy = #"{"phaseIcon":"moon.zzz.fill","targetDate":1800000000,"phaseLabel":"Asleep","updatedAt":1800000000,"tint":"asleep"}"#
        try Data(legacy.utf8).write(to: try XCTUnwrap(store.fileURL))
        let p = try XCTUnwrap(store.loadPayload())
        XCTAssertEqual(p.babies.count, 1); XCTAssertEqual(p.babies[0].id, ""); XCTAssertEqual(p.babies[0].name, "")
        XCTAssertNil(p.activeBabyId)
        XCTAssertEqual(ComplicationBabyResolver.resolve(payload: p, configuredId: nil)?.phaseLabel, "Asleep")
        XCTAssertEqual(ComplicationBabyResolver.resolve(payload: p, configuredId: b)?.phaseLabel, "Asleep", "a pinned baby falls back to the one entry")
        XCTAssertEqual(WatchBabyDirectory.all(p), [], "the synthetic entry is never offered in the picker")
        XCTAssertEqual(ComplicationLinks.url(resolvedBabyId: p.babies[0].id), ComplicationLinks.now)
        XCTAssertNil(ComplicationStore.decodePayload(Data(legacy.utf8)), "a legacy snapshot is never accepted over the wire")
        let legacyWithExtra = #"{"phaseIcon":"x","phaseLabel":"Asleep","updatedAt":1800000000,"name":"Arden"}"#
        try Data(legacyWithExtra.utf8).write(to: try XCTUnwrap(store.fileURL))
        XCTAssertNil(store.loadPayload(), "v1 is bounded to the snapshot's seven keys")
    }

    func testDecodeRejectsAnotherVersionAndNonUUIDIds() throws {
        var wrongVersion = two(); wrongVersion.version = 3
        XCTAssertNil(ComplicationStore.encodePayload(wrongVersion))
        let good = try XCTUnwrap(ComplicationStore.encodePayload(two()))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])
        object["version"] = 1
        XCTAssertNil(ComplicationStore.decodePayload(json(object)))
        object["version"] = 2; object["activeBabyId"] = "../../etc"
        XCTAssertNil(ComplicationStore.decodePayload(json(object)))
        object["activeBabyId"] = a
        var babies = try XCTUnwrap(object["babies"] as? [[String: Any]]); babies[1]["id"] = "not-a-uuid"; object["babies"] = babies
        XCTAssertNil(ComplicationStore.decodePayload(json(object)))
        babies[1]["id"] = b.uppercased(); object["babies"] = babies; object["activeBabyId"] = a.uppercased()
        let lowered = try XCTUnwrap(ComplicationStore.decodePayload(json(object)))
        XCTAssertEqual(lowered.babies[1].id, b); XCTAssertEqual(lowered.activeBabyId, a)
        XCTAssertNil(ComplicationStore.encodePayload(payload([ComplicationBabyEntry(id: "x", name: "X", snapshot: face())])))
    }

    func testWipeRemovesTheFileThroughProtectedFile() throws {
        let store = ComplicationStore(directory: Fixture.tempDir())
        store.savePayload(two())
        XCTAssertTrue(store.wipe())
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.fileURL).path))
        XCTAssertNil(store.loadPayload())
        XCTAssertTrue(try src("LullWatchShared/ComplicationSnapshot.swift").contains("return ProtectedFile.remove(url)"))
    }

    func testDiffersInContentIgnoresTimestampsOnly() {
        XCTAssertFalse(two(at: 300).differsInContent(from: two()))
        var renamed = two(); renamed.babies[1].name = "Mila"
        XCTAssertTrue(renamed.differsInContent(from: two())); XCTAssertTrue(renamed.rosterDiffers(from: two()))
        var switched = two(); switched.activeBabyId = b
        XCTAssertTrue(switched.differsInContent(from: two())); XCTAssertFalse(switched.rosterDiffers(from: two()))
        var phase = two(); phase.babies[0].phaseLabel = "Awake"
        XCTAssertTrue(phase.differsInContent(from: two()))
        XCTAssertTrue(two().differsInContent(from: nil))
    }

    // MARK: 2. Allowlist on both sides

    func testAllowlistRejectsUnexpectedKeysOnEncodeAndDecode() throws {
        let good = try XCTUnwrap(ComplicationStore.encodePayload(two()))
        XCTAssertTrue(ComplicationStore.hasOnlyAllowedKeys(good))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])
        for (key, value) in [("token", "lull_dt_x"), ("events", "[]")] as [(String, Any)] {
            var bad = object; bad[key] = value
            XCTAssertFalse(ComplicationStore.hasOnlyAllowedKeys(json(bad)), key)
            XCTAssertNil(ComplicationStore.decodePayload(json(bad)), key)
        }
        var babies = try XCTUnwrap(object["babies"] as? [[String: Any]])
        for key in ["birthDate", "notes", "chat"] {
            var bad = babies; bad[0][key] = "x"; object["babies"] = bad
            XCTAssertFalse(ComplicationStore.hasOnlyAllowedKeys(json(object)), key)
            XCTAssertNil(ComplicationStore.decodePayload(json(object)), key)
        }
        babies[0]["id"] = a; object["babies"] = babies
        XCTAssertFalse(ComplicationStore.hasOnlyAllowedKeys(Data("[1,2]".utf8)))
        XCTAssertEqual(ComplicationBabyEntry.allowedKeys, ComplicationSnapshot.allowedKeys.union(["id", "name"]))
        XCTAssertEqual(ComplicationPayload.allowedKeys, ["version", "activeBabyId", "updatedAt", "babies"])
        // write side: the encoder checks the bytes it produced
        let codec = try src("LullWatchShared/ComplicationSnapshot.swift")
        XCTAssertTrue(codec.contains("guard let data = try? encoder.encode(payload), hasOnlyAllowedKeys(data) else { return nil }"))
        XCTAssertTrue(codec.contains("guard hasOnlyAllowedKeys(data) else { return nil }"))
    }

    func testEncodedPayloadHoldsExactlyTheAllowedKeys() throws {
        let data = try XCTUnwrap(ComplicationStore.encodePayload(two()))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ComplicationPayload.allowedKeys)
        for entry in try XCTUnwrap(object["babies"] as? [[String: Any]]) { XCTAssertEqual(Set(entry.keys), ComplicationBabyEntry.allowedKeys) }
    }

    // MARK: Watch multi-baby publish

    @MainActor func testPublishWritesEveryBabyAndReloadsOnlyOnAChange() throws {
        var s = Fixture.snapshot(babies: [Fixture.baby(a, "Arden"), Fixture.baby(b, "Mia", color: 1)])
        s.events[b] = [Fixture.sleep(open: true)]
        let store = Fixture.store(snapshot: s)
        var reloads = 0, invalidations = 0
        store.reloadComplications = { reloads += 1 }
        store.invalidateRecommendations = { invalidations += 1 }
        store.publishComplication(); store.publishComplication()
        let p = try XCTUnwrap(store.complication.loadPayload())
        XCTAssertEqual(p.babies.map(\.id), [a, b]); XCTAssertEqual(p.babies.map(\.name), ["Arden", "Mia"])
        XCTAssertEqual(p.activeBabyId, a)
        XCTAssertEqual(p.babies[1].phaseLabel, "Asleep", "the pinned sibling stays current")
        XCTAssertEqual(reloads, 1); XCTAssertEqual(invalidations, 1, "the picker's babies appeared")
        store.selectBaby(b)
        XCTAssertEqual(reloads, 2); XCTAssertEqual(invalidations, 1, "same roster: no new recommendations")
    }

    // MARK: 3. Receiver: signed-out drop, order, stale, empty wipe

    @MainActor func receiver(_ store: WatchStore) -> WatchConnectivityReceiver {
        let r = WatchConnectivityReceiver(); r.attach(store, activate: false); return r
    }
    func encoded(_ p: ComplicationPayload) -> Data { ComplicationStore.encodePayload(p)! }

    @MainActor func testReceiverWritesAValidPayloadAndReloadsOnlyOnAChange() throws {
        let store = Fixture.store()
        var reloads = 0
        store.reloadComplications = { reloads += 1 }
        let r = receiver(store)
        r.handle(["type": "complication", "payload": encoded(two())])
        XCTAssertEqual(store.complication.loadPayload(), two())
        r.handle(["type": "complication", "payload": encoded(two(at: 60))])
        XCTAssertEqual(reloads, 1, "same content: no reload")
        r.handleContext(["signedIn": true, "complication": encoded(two(at: 120))])
        XCTAssertEqual(store.complication.loadPayload()?.updatedAt, now.addingTimeInterval(120))
        r.handle(["type": "complication", "payload": Data("{\"version\":2,\"token\":\"lull_dt_x\"}".utf8)])
        XCTAssertEqual(store.complication.loadPayload()?.updatedAt, now.addingTimeInterval(120), "an allowlist failure is dropped")
    }

    @MainActor func testReceiverDropsPayloadsWhileSignedOut() {
        let store = Fixture.store(signedIn: false)
        var reloads = 0
        store.reloadComplications = { reloads += 1 }
        let r = receiver(store)
        r.handle(["type": "complication", "payload": encoded(two())])
        r.handleContext(["signedIn": true, "complication": encoded(two())])
        XCTAssertNil(store.complication.loadPayload())
        XCTAssertEqual(store.receiveComplication(two()), .droppedSignedOut)
        XCTAssertEqual(reloads, 0)
    }

    @MainActor func testSignOutIsProcessedBeforeAnyComplicationPayload() {
        let store = Fixture.store()
        store.complication.savePayload(two())
        let r = receiver(store)
        r.handleContext(["signedIn": false, "complication": encoded(two(at: 60))])
        XCTAssertFalse(store.isSignedIn)
        XCTAssertNil(store.complication.loadPayload(), "the wipe wins: the face never comes back")
        let again = Fixture.store()
        receiver(again).handle(["type": "signOut", "payload": encoded(two(at: 60))])
        XCTAssertFalse(again.isSignedIn); XCTAssertNil(again.complication.loadPayload())
    }

    @MainActor func testStalePayloadsAreDiscarded() {
        let store = Fixture.store()
        store.complication.savePayload(two(at: 300))
        var changed = two(); changed.babies[0].phaseLabel = "Awake"
        XCTAssertEqual(store.receiveComplication(changed), .stale)
        XCTAssertEqual(store.complication.loadPayload()?.babies[0].phaseLabel, "Nap soon")
    }

    @MainActor func testAValidEmptyPayloadWipesAndReloads() {
        let store = Fixture.store()
        store.complication.savePayload(two())
        var reloads = 0, invalidations = 0
        store.reloadComplications = { reloads += 1 }
        store.invalidateRecommendations = { invalidations += 1 }
        receiver(store).handle(["type": "complication", "payload": encoded(.empty(at: now.addingTimeInterval(10)))])
        XCTAssertNil(store.complication.loadPayload())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.complication.fileURL!.path))
        XCTAssertEqual(reloads, 1); XCTAssertEqual(invalidations, 1)
        XCTAssertTrue(store.isSignedIn, "an empty family is not a sign-out")
    }

    func testReceiverHandlesSignOutFirstAndDecodesThroughTheAllowlist() throws {
        let source = try src("LullWatch/App/WatchConnectivityReceiver.swift")
        let signOut = try XCTUnwrap(source.range(of: "message[\"type\"] as? String == \"signOut\" || message[\"signedIn\"] as? Bool == false"))
        let complication = try XCTUnwrap(source.range(of: "case \"complication\":"))
        XCTAssertLessThan(signOut.lowerBound, complication.lowerBound)
        XCTAssertTrue(source.contains("guard let store, store.isSignedIn, let data = raw as? Data, let payload = ComplicationStore.decodePayload(data)"))
    }

    // MARK: 4. Standalone app refresh

    @MainActor func testAppRefreshSignedOutMakesNoCallsNoRequestAuthNoWipeAndNoSchedule() async {
        StubTransport.reset()
        StubTransport.handler = { _ in (200, Data("{}".utf8)) }
        let dir = Fixture.tempDir()
        let store = Fixture.store(signedIn: false, dir: dir)
        ComplicationStore(directory: dir).savePayload(two())   // a face from before (BFU: the Keychain is still locked)
        var asked = 0, schedules = 0, reloads = 0
        store.requestAuth = { asked += 1 }
        store.reloadComplications = { reloads += 1 }
        let scheduled = await WatchBackgroundRefresh.run(store: store, isDemo: false) { _ in schedules += 1 }
        XCTAssertFalse(scheduled)
        XCTAssertEqual(StubTransport.seen.count, 0); XCTAssertEqual(asked, 0); XCTAssertEqual(schedules, 0); XCTAssertEqual(reloads, 0)
        XCTAssertNotNil(store.complication.loadPayload(), "no wipe")
    }

    @MainActor func testAppRefreshInDemoDoesNothing() async {
        StubTransport.reset()
        let store = Fixture.store()
        var schedules = 0
        let scheduled = await WatchBackgroundRefresh.run(store: store, isDemo: true) { _ in schedules += 1 }
        XCTAssertFalse(scheduled); XCTAssertEqual(schedules, 0); XCTAssertEqual(StubTransport.seen.count, 0)
        XCTAssertFalse(WatchBackgroundRefresh.scheduleIfSignedIn(store: store, isDemo: true) { _ in schedules += 1 })
    }

    @MainActor func testAppRefreshReloadsTheKeychainFirstThenPullsAndReschedules() async throws {
        StubTransport.reset()
        let babies = try JSONSerialization.jsonObject(with: LullJSON.encoder.encode([Fixture.baby(a, "Arden")]))
        let list = json(["babies": babies])
        StubTransport.handler = { req in
            if req.url?.path.hasSuffix("/babies") == true { return (200, list) }
            return (200, Data(#"{"events":[],"cursor":"c1","hasMore":false}"#.utf8))
        }
        let vault = MemoryVault()
        let store = Fixture.store(signedIn: false, vault: vault)
        XCTAssertFalse(store.isSignedIn)
        vault.set("lull_dt_" + String(repeating: "C", count: 43))   // first unlock happened since launch
        var at: Date?
        let scheduled = await WatchBackgroundRefresh.run(store: store, isDemo: false) { at = $0 }
        XCTAssertTrue(scheduled); XCTAssertTrue(store.isSignedIn)
        XCTAssertEqual(at, now.addingTimeInterval(WatchBackgroundRefresh.interval))
        XCTAssertGreaterThanOrEqual(WatchBackgroundRefresh.interval, 30 * 60); XCTAssertLessThanOrEqual(WatchBackgroundRefresh.interval, 45 * 60)
        XCTAssertGreaterThan(StubTransport.seen.count, 0)
        XCTAssertEqual(store.complication.loadPayload()?.babies.map(\.id), [a])
    }

    @MainActor func testAppRefreshThatHitsA401DoesNotReschedule() async {
        StubTransport.reset()
        StubTransport.handler = { _ in (401, Data("{}".utf8)) }
        let store = Fixture.store()
        var schedules = 0
        let scheduled = await WatchBackgroundRefresh.run(store: store, isDemo: false) { _ in schedules += 1 }
        XCTAssertFalse(scheduled); XCTAssertEqual(schedules, 0); XCTAssertFalse(store.isSignedIn)
    }

    func testAppRefreshIsWiredAtLaunchWithTheCompanionReceiver() throws {
        let app = try src("LullWatch/App/LullWatchApp.swift")
        XCTAssertTrue(app.contains(".backgroundTask(.appRefresh(WatchBackgroundRefresh.identifier))"))
        XCTAssertEqual(WatchBackgroundRefresh.identifier, "baby.lull.app.watch.refresh")
        XCTAssertTrue(app.contains("connectivity.attach(store)"))
        XCTAssertTrue(app.contains("store.reloadComplications = { WidgetCenter.shared.reloadTimelines(ofKind: ComplicationStore.complicationKind) }"))
        XCTAssertTrue(app.contains("func applicationDidFinishLaunching()"), "a background launch wires too")
        XCTAssertFalse(app.contains("init() { WatchRuntime.shared.wire() }"), "LUL-39: wiring in App.init() aborts the launch (no WKApplicationDelegate yet)")
        XCTAssertTrue(try src("LullWatchWidgets/LullWatchWidgets.swift").contains("static let kind = ComplicationStore.complicationKind"))
    }

    // MARK: 5. Resolver, picker query, deep links

    func testResolverFollowsActivePinsAndFallsBack() {
        let p = two()
        XCTAssertEqual(ComplicationBabyResolver.resolve(payload: p, configuredId: nil)?.id, a, "nil follows the active baby")
        XCTAssertEqual(ComplicationBabyResolver.resolve(payload: p, configuredId: b.uppercased())?.id, b, "a pinned UUID resolves Baby B")
        XCTAssertEqual(ComplicationBabyResolver.resolve(payload: p, configuredId: "9b1d2c3e-0000-4000-8000-0000000000ff")?.id, a, "a deleted pin falls back")
        var noActive = p; noActive.activeBabyId = nil
        XCTAssertEqual(ComplicationBabyResolver.resolve(payload: noActive, configuredId: nil)?.id, a, "else the first")
        XCTAssertNil(ComplicationBabyResolver.resolve(payload: nil, configuredId: b), "signed out: the cached configuration is ignored")
        XCTAssertNil(ComplicationBabyResolver.resolve(payload: .empty(at: now), configuredId: b))
    }

    func testPickerOffersOnlyLiveBabiesAndNoneWhenSignedOut() throws {
        XCTAssertEqual(WatchBabyDirectory.all(nil), [])
        XCTAssertEqual(WatchBabyDirectory.entries(for: [a, b], in: nil), [], "never a synthesized stub")
        XCTAssertEqual(WatchBabyDirectory.all(two()).map(\.name), ["Arden", "Mia"])
        XCTAssertEqual(WatchBabyDirectory.entries(for: [b.uppercased(), "9b1d2c3e-0000-4000-8000-0000000000ff"], in: two()).map(\.id), [b])
        let entity = try src("LullWatchWidgets/WatchBabyEntity.swift")
        XCTAssertTrue(entity.contains("static let isDiscoverable = false"))
        XCTAssertFalse(entity.contains("IndexedEntity"), "no Spotlight, Siri or Shortcuts exposure")
        XCTAssertTrue(entity.contains("WatchBabyDirectory.entries(for: identifiers, in: ComplicationStore().loadPayload())"))
        XCTAssertTrue(entity.contains("WatchBabyDirectory.all(ComplicationStore().loadPayload())"))
    }

    func testWidgetURLRequiresAUUID() {
        XCTAssertEqual(ComplicationLinks.url(resolvedBabyId: b), URL(string: "lull://baby/\(b)"))
        XCTAssertEqual(ComplicationLinks.url(resolvedBabyId: b.uppercased()), URL(string: "lull://baby/\(b)"))
        XCTAssertEqual(ComplicationLinks.url(resolvedBabyId: nil), URL(string: "lull://watch/now"))
        XCTAssertEqual(ComplicationLinks.url(resolvedBabyId: "x/../../y"), URL(string: "lull://watch/now"))
        XCTAssertEqual(ComplicationLinks.url(resolvedBabyId: ""), URL(string: "lull://watch/now"))
    }

    @MainActor func testOpenDoesNothingWhileSignedOut() {
        let store = Fixture.store(snapshot: Fixture.snapshot(babies: [Fixture.baby(a, "Arden"), Fixture.baby(b, "Mia")]))
        store.wipeEverything()
        store.page = .history
        store.open(URL(string: "lull://baby/\(b)")!)
        store.open(URL(string: "lull://watch/now")!)
        XCTAssertEqual(store.page, .history)
        XCTAssertNil(store.activeBabyId)
    }

    func testProviderResolvesFromTheLivePayloadAndNeverRendersTheConfiguredName() throws {
        let widget = try src("LullWatchWidgets/LullWatchWidgets.swift")
        XCTAssertTrue(widget.contains("ComplicationBabyResolver.resolve(payload: ComplicationStore().loadPayload(), configuredId: configuration.baby?.id)"))
        XCTAssertFalse(widget.contains("configuration.baby?.name"))
        XCTAssertFalse(widget.contains("baby.name"))
        XCTAssertTrue(widget.contains(".widgetURL(ComplicationLinks.url(resolvedBabyId: entry.resolvedBabyId))"))
        XCTAssertTrue(widget.contains("AppIntentConfiguration(kind: Self.kind, intent: SelectWatchBabyIntent.self"))
    }
}
