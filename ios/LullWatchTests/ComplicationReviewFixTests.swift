import XCTest
@testable import LullWatch

/// PR #268 review: regressions for the stale-clobber, the connectivity wake, the background auth request, the empty-family refresh and the
/// picker name.
final class ComplicationReviewFixTests: XCTestCase {
    let now = Fixture.now
    let a = Fixture.baby1

    func src(_ relative: String) throws -> String {
        let path = #filePath.replacingOccurrences(of: "LullWatchTests/ComplicationReviewFixTests.swift", with: relative)
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    @MainActor func receiver(_ store: WatchStore) -> WatchConnectivityReceiver {
        let r = WatchConnectivityReceiver(); r.attach(store, activate: false); return r
    }

    // MARK: 1. The iPhone's fresher face is never overwritten from the Watch's stale cache

    @MainActor func testContextAfterAComplicationTransferDoesNotClobberItWithTheStaleCache() throws {
        // the Watch's cache has no sleep for Baby A ("Awake"); the iPhone knows Baby A fell asleep
        let store = Fixture.store(snapshot: Fixture.snapshot(), clock: { Fixture.now.addingTimeInterval(125) })
        XCTAssertEqual(store.nowState(at: now.addingTimeInterval(125)).complication(now: now).phaseLabel, "Awake")
        var reloads = 0
        store.reloadComplications = { reloads += 1 }
        let asleep = ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: now.addingTimeInterval(-600), phaseLabel: "Asleep", updatedAt: now.addingTimeInterval(120),
                                          tint: .asleep, trackStart: now.addingTimeInterval(-600), trackEnd: now.addingTimeInterval(1800))
        let payload = ComplicationPayload(activeBabyId: a, updatedAt: now.addingTimeInterval(120), babies: [ComplicationBabyEntry(id: a, name: "Arden", snapshot: asleep)])
        let data = try XCTUnwrap(ComplicationStore.encodePayload(payload))
        let r = receiver(store)
        r.handle(["type": "complication", "payload": data])            // transferCurrentComplicationUserInfo
        r.handleContext(["signedIn": true, "activeBabyId": a, "lastMl": 150, "complication": data])   // then the context
        XCTAssertEqual(store.complication.loadPayload()?.babies.first?.phaseLabel, "Asleep")
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(store.snapshot.lastMl, 150, "the hints are still applied")
    }

    @MainActor func testHintsAloneNeverRebuildTheFace() {
        let store = Fixture.store()
        var reloads = 0
        store.reloadComplications = { reloads += 1 }
        store.applyHints(WatchHints(activeBabyId: a, lastMl: 90, signedIn: true))
        XCTAssertNil(store.complication.loadPayload())
        XCTAssertEqual(reloads, 0)
        XCTAssertEqual(store.snapshotStore.load()?.lastMl, 90, "but they are saved")
    }

    // MARK: 2. The .watchConnectivity wake waits for deliveries (bounded)

    @MainActor func testDrainWaitsForAnInFlightDelivery() async {
        let r = receiver(Fixture.store())
        r.deliveries.begin()
        let counter = r.deliveries
        Task.detached { try? await Task.sleep(for: .milliseconds(200)); counter.end() }
        let start = Date()
        let drained = await r.drain(timeout: 5, isActivated: { true }, hasContentPending: { false }, poll: 0.02)
        XCTAssertTrue(drained)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.15)
        XCTAssertEqual(r.deliveries.inFlight, 0)
    }

    @MainActor func testDrainGivesUpAfterItsTimeout() async {
        let r = receiver(Fixture.store())
        r.deliveries.begin()
        let start = Date()
        let drained = await r.drain(timeout: 0.3, isActivated: { true }, hasContentPending: { false }, poll: 0.02)
        XCTAssertFalse(drained)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        r.deliveries.end()
        let pending = await r.drain(timeout: 0.2, isActivated: { true }, hasContentPending: { true }, poll: 0.02)
        XCTAssertFalse(pending, "content still pending")
        let inactive = await r.drain(timeout: 0.2, isActivated: { false }, hasContentPending: { false }, poll: 0.02)
        XCTAssertFalse(inactive, "not activated yet")
        let done = await r.drain(timeout: 0.2, isActivated: { true }, hasContentPending: { false }, poll: 0.02)
        XCTAssertTrue(done)
    }

    @MainActor func testACancelledDrainReturnsPromptly() async {
        let r = receiver(Fixture.store())
        r.deliveries.begin()   // never ends: only the cancellation can stop the wait
        let start = Date()
        let task = Task { @MainActor in await r.drain(timeout: 5, isActivated: { true }, hasContentPending: { false }, poll: 0.02) }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let drained = await task.value
        XCTAssertFalse(drained)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "no spin until the 5 s deadline")
        let cancelledFirst = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await r.drain(timeout: 5, isActivated: { true }, hasContentPending: { false }, poll: 0.02)
        }
        let t0 = Date()
        let second = await cancelledFirst.value
        XCTAssertFalse(second); XCTAssertLessThan(Date().timeIntervalSince(t0), 1)
        r.deliveries.end()
    }

    func testTheWatchConnectivityBackgroundTaskIsWired() throws {
        let app = try src("LullWatch/App/LullWatchApp.swift")
        XCTAssertTrue(app.contains(".backgroundTask(.watchConnectivity) {"))
        XCTAssertTrue(app.contains("await WatchRuntime.shared.connectivityWake()"))
        XCTAssertTrue(app.contains("hasContentPending: { WCSession.default.hasContentPending }"))
        let receiver = try src("LullWatch/App/WatchConnectivityReceiver.swift")
        XCTAssertEqual(receiver.components(separatedBy: "deliver {").count - 1, 4, "every delegate delivery is counted")
    }

    // MARK: 3. Activation asks for a token only in the foreground

    @MainActor func testBackgroundActivationWhileSignedOutNeverRequestsAuth() {
        let store = Fixture.store(signedIn: false)
        var asked = 0
        let r = receiver(store)
        store.requestAuth = { asked += 1 }
        r.isForeground = { false }
        r.activationCompleted(context: [:])
        XCTAssertEqual(asked, 0)
        r.isForeground = { true }
        r.activationCompleted(context: [:])
        XCTAssertEqual(asked, 1, "on screen, a signed-out Watch still asks")
    }

    @MainActor func testActivationReloadsTheKeychainBeforeDecidingToAsk() {
        let vault = MemoryVault()
        let store = Fixture.store(signedIn: false, vault: vault)
        vault.set("lull_dt_" + String(repeating: "D", count: 43))   // first unlock happened after launch
        var asked = 0
        let r = receiver(store)
        store.requestAuth = { asked += 1 }
        r.isForeground = { true }
        r.activationCompleted(context: [:])
        XCTAssertTrue(store.isSignedIn)
        XCTAssertEqual(asked, 0)
    }

    // MARK: 4. A refresh that finds no baby wipes the face

    @MainActor func testRefreshWithNoBabiesWipesTheComplication() async {
        StubTransport.reset()
        StubTransport.handler = { _ in (200, Data(#"{"babies":[]}"#.utf8)) }
        let store = Fixture.store()
        store.publishComplication()
        XCTAssertNotNil(store.complication.loadPayload())
        var reloads = 0, invalidations = 0
        store.reloadComplications = { reloads += 1 }
        store.invalidateRecommendations = { invalidations += 1 }
        await store.refresh()
        XCTAssertNil(store.complication.loadPayload())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.complication.fileURL!.path))
        XCTAssertEqual(reloads, 1); XCTAssertEqual(invalidations, 1)
        XCTAssertTrue(store.isSignedIn)
        await store.refresh()
        XCTAssertEqual(reloads, 1, "nothing left to wipe: no second reload")
    }

    // MARK: 7. Picker names match the iPhone's

    @MainActor func testBlankNamesBecomeBabyAsOnTheIPhone() throws {
        XCTAssertEqual(WatchStore.pickerName(nil), "Baby")
        XCTAssertEqual(WatchStore.pickerName("   \n"), "Baby")
        XCTAssertEqual(WatchStore.pickerName("  Mia "), "Mia")
        var blank = Fixture.baby(a, "Arden"); blank.name = "  "
        let store = Fixture.store(snapshot: Fixture.snapshot(babies: [blank]))
        store.publishComplication()
        XCTAssertEqual(store.complication.loadPayload()?.babies.map(\.name), ["Baby"])
    }
}
