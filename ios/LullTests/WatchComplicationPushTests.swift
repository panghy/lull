import XCTest
@testable import Lull

/// LUL-31: the iPhone pushes every baby's Watch face (`ComplicationPayload`) the moment its cache changes: deduplicated against Apple's
/// 50-a-day budget, in one non-clobbering `applicationContext`, wiped on sign-out and when no baby is left, and free of any secret.
@MainActor final class WatchComplicationPushTests: XCTestCase {
    let a = "9b1d2c3e-0000-4000-8000-0000000000a1"
    let b = "9b1d2c3e-0000-4000-8000-0000000000a2"
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    var transport: FakeWatchTransport!
    var api: MockAPIClient!
    var defaults: UserDefaults!
    var signedIn = true
    var payload: ComplicationPayload?

    override func setUp() async throws {
        transport = FakeWatchTransport()
        api = MockAPIClient(clock: { Date() }, seed: false)
        defaults = UserDefaults(suiteName: "lull.test.watch.\(UUID().uuidString)")
        signedIn = true
        payload = two()
    }

    func face(_ label: String) -> ComplicationSnapshot {
        ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: now, phaseLabel: label, updatedAt: now, tint: .asleep, trackStart: now, trackEnd: now.addingTimeInterval(1800))
    }
    func two(at offset: TimeInterval = 0, label: String = "Asleep") -> ComplicationPayload {
        ComplicationPayload(activeBabyId: a, updatedAt: now.addingTimeInterval(offset),
                            babies: [ComplicationBabyEntry(id: a, name: "Theo", snapshot: face("Nap soon")), ComplicationBabyEntry(id: b, name: "Mia", snapshot: face(label))])
    }

    func bridge() -> PhoneWatchBridge {
        PhoneWatchBridge(transport: transport, api: api, defaults: defaults, appBuild: "1.1 (7)", isSignedIn: { [unowned self] in signedIn },
                         hints: { [unowned self] in PhoneWatchBridge.Hints(activeBabyId: a, lastMl: 130, lastMilk: "formula", lastLocation: "crib") },
                         clock: { [unowned self] in now }, complication: { [unowned self] in payload }, wait: { _ in })
    }

    func decoded(_ any: Any?) -> ComplicationPayload? { (any as? Data).flatMap { ComplicationStore.decodePayload($0) } }

    // MARK: 1. Dedupe and the explicit wipe

    func testIdenticalPayloadsAreSentOnceAndAnEmptyFamilyPushesAnExplicitWipe() {
        let br = bridge()
        br.publishComplication()
        payload = two(at: 600)   // the same faces, a later timestamp
        br.publishComplication(); br.publishComplication()
        XCTAssertEqual(transport.complicationTransfers.count, 1, "differsInContent == false: no transfer")
        XCTAssertEqual(transport.contexts.count, 1)
        XCTAssertEqual(decoded(transport.complicationTransfers[0]["payload"]), two())
        XCTAssertEqual(transport.complicationTransfers[0]["type"] as? String, "complication")

        payload = two(at: 900, label: "Awake")
        br.publishComplication()
        XCTAssertEqual(transport.complicationTransfers.count, 2, "a changed face goes")

        payload = .empty(at: now.addingTimeInterval(1000))   // the last baby removed
        br.publishComplication()
        XCTAssertEqual(transport.complicationTransfers.count, 3)
        XCTAssertEqual(decoded(transport.complicationTransfers[2]["payload"])?.babies, [])
        br.publishComplication()
        XCTAssertEqual(transport.complicationTransfers.count, 3, "the same wipe does not spend the budget again")
        XCTAssertEqual(decoded(transport.contexts.last?["complication"])?.babies, [], "but is never a no-op: the context says it again")
        XCTAssertEqual(transport.contexts.count, 4)
    }

    // MARK: 2. Free plan: no plan-derived cue

    func testFreeFamilyGetsNoPlanDerivedCue() throws {
        let row = PlanRow(id: "n", kind: PlanKind.nap, earliest: now.addingTimeInterval(-1200), likely: now.addingTimeInterval(600), latest: now.addingTimeInterval(1800))
        let plan = PlanDTO(rows: [row], dayStart: now.addingTimeInterval(-7200), createdAt: now.addingTimeInterval(-7200))
        let woke = EventDTO(type: EventKind.sleep, start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-3600), source: "tap", updatedAt: now)
        let baby = ComplicationPayloadBuilder.Baby(id: a.uppercased(), name: "Theo", events: [woke], plan: plan)
        let paid = try XCTUnwrap(ComplicationPayloadBuilder.entry(baby, now: now, isFree: false))
        XCTAssertEqual(paid.phaseLabel, "Nap soon"); XCTAssertEqual(paid.targetDate, row.likely)
        let free = try XCTUnwrap(ComplicationPayloadBuilder.entry(baby, now: now, isFree: true))
        XCTAssertEqual(free.snapshot, WatchNowState.compute(events: [woke], plan: nil, now: now).complication(now: now), "plan = nil when Free")
        XCTAssertEqual(free.phaseLabel, "Awake"); XCTAssertNotEqual(free.targetDate, row.likely)
        XCTAssertEqual(free.id, a, "ids are lower-cased")
        let p = ComplicationPayloadBuilder.payload(babies: [baby, ComplicationPayloadBuilder.Baby(id: "nope", name: "X", events: [], plan: nil)],
                                                   activeBabyId: b, now: now, isFree: true)
        XCTAssertEqual(p.babies.map(\.id), [a], "a non-UUID id never leaves"); XCTAssertEqual(p.activeBabyId, a)
        XCTAssertTrue(p.isValid)
    }

    func testBecomingFreeAndEveryChokepointPublishTheComplication() throws {
        let path = #filePath.replacingOccurrences(of: "LullTests/WatchComplicationPushTests.swift", with: "Lull/App/AppEnvironment.swift")
        let src = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(src.contains("complication: { [store, billing] in WatchComplicationBuilder.make(store: store, isFree: billing.isFree) }"))
        let free = try XCTUnwrap(src.range(of: "billing.onBecameFree = {"))
        let freeBody = src[free.upperBound...].prefix(400)
        XCTAssertTrue(freeBody.contains("self?.watchBridge.publishComplication()"))
        XCTAssertTrue(src.contains("store.onBabyRemoved = { [weak self] in self?.widgets.babyRemoved(); self?.watchBridge.publishComplication() }"))
        XCTAssertTrue(src.contains("store.onBabyEdited = { [weak self] in self?.widgets.schedule(); self?.watchBridge.publishComplication() }"))
        XCTAssertTrue(src.contains("self?.watchBridge.scheduleComplication()"), "every log, edit, delete and plan change")
        XCTAssertGreaterThanOrEqual(src.components(separatedBy: "self?.watchBridge.publishComplication()").count - 1, 5)
        XCTAssertTrue(src.contains("watchBridge.signedOut()"))
        XCTAssertFalse(src.contains("ComplicationStore()"), "the iPhone never opens the Watch App Group")
        let builder = try String(contentsOfFile: path.replacingOccurrences(of: "App/AppEnvironment.swift", with: "Watch/WatchComplicationBuilder.swift"), encoding: .utf8)
        XCTAssertTrue(builder.contains("isFree: isFree"))
    }

    func testTheSilentPushNeverForwardsItsUserInfo() throws {
        let path = #filePath.replacingOccurrences(of: "LullTests/WatchComplicationPushTests.swift", with: "Lull/Notifications/Notifications.swift")
        let src = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(src.contains("if ok, env.session.token != nil { env.watchBridge.publishComplication() }"))
        XCTAssertFalse(src.contains("transferCurrentComplicationUserInfo(userInfo"))
    }

    // MARK: 3. One context, never clobbered; sign-out

    func testHintsAndComplicationShareOneContextInEitherOrder() throws {
        let br = bridge()
        br.publishComplication()
        br.publishHints()
        var c = try XCTUnwrap(transport.contexts.last)
        XCTAssertEqual(c["lastMl"] as? Int, 130); XCTAssertEqual(c["activeBabyId"] as? String, a)
        XCTAssertEqual(decoded(c["complication"]), two(), "hints after the complication keep it")
        payload = two(at: 60, label: "Awake")
        br.publishComplication()
        c = try XCTUnwrap(transport.contexts.last)
        XCTAssertEqual(c["lastMilk"] as? String, "formula", "the complication after hints keeps them")
        XCTAssertEqual(decoded(c["complication"])?.babies[1].phaseLabel, "Awake")
        XCTAssertEqual(Set(c.keys), ["activeBabyId", "lastMl", "lastMilk", "lastLocation", "signedIn", "snapshotUpdatedAt", "complication"])
    }

    func testSignOutClearsTheLastPayloadZeroesTheContextAndTellsTheComplication() throws {
        let br = bridge()
        br.publishComplication()
        XCTAssertNotNil(br.lastPushedPayload)
        signedIn = false
        br.signedOut()
        XCTAssertNil(br.lastPushedPayload)
        let c = try XCTUnwrap(transport.contexts.last)
        XCTAssertEqual(Set(c.keys), ["signedIn", "snapshotUpdatedAt"])
        XCTAssertEqual(c["signedIn"] as? Bool, false)
        XCTAssertEqual(transport.complicationTransfers.last?["type"] as? String, "signOut")
        XCTAssertEqual(transport.complicationTransfers.last?.count, 1)
        XCTAssertEqual(transport.messages.last?["type"] as? String, "signOut", "the normal sign-out message too")
        // signed out: nothing more is published
        br.publishComplication(); br.publishHints()
        XCTAssertEqual(transport.contexts.count, 2)
        // a later sign-in sends the face again (the dedupe was cleared)
        signedIn = true
        br.publishComplication()
        XCTAssertEqual(transport.complicationTransfers.filter { $0["type"] as? String == "complication" }.count, 2)
    }

    func testSignOutWithoutBudgetStillWipesThroughTheContext() {
        transport.remainingComplicationUserInfoTransfers = 0
        bridge().signedOut()
        XCTAssertTrue(transport.complicationTransfers.isEmpty)
        XCTAssertEqual(transport.contexts.last?["signedIn"] as? Bool, false)
    }

    // MARK: 4. Quota, activation buffering, no secrets

    func testQuotaZeroOrComplicationOffFallsBackToTheContext() {
        transport.remainingComplicationUserInfoTransfers = 0
        let br = bridge()
        br.publishComplication()
        XCTAssertTrue(transport.complicationTransfers.isEmpty)
        XCTAssertEqual(decoded(transport.contexts.last?["complication"]), two())

        transport.remainingComplicationUserInfoTransfers = 10; transport.isComplicationEnabled = false
        payload = two(at: 60, label: "Awake")
        br.publishComplication()
        XCTAssertTrue(transport.complicationTransfers.isEmpty)
        XCTAssertEqual(decoded(transport.contexts.last?["complication"])?.babies[1].phaseLabel, "Awake")
    }

    func testNothingGoesWithoutAPairedWatchWithTheAppOrSignedOut() {
        transport.isWatchAppInstalled = false
        bridge().publishComplication()
        transport.isWatchAppInstalled = true; signedIn = false
        bridge().publishComplication()
        XCTAssertTrue(transport.everythingSent.isEmpty); XCTAssertTrue(transport.contexts.isEmpty)
    }

    func testUpdatesBeforeActivationAreBufferedAndFlushedOnActivation() {
        transport.isActivated = false
        let br = bridge(); br.start()
        br.publishComplication()
        XCTAssertTrue(transport.complicationTransfers.isEmpty); XCTAssertTrue(transport.contexts.isEmpty)
        transport.completeActivation()
        XCTAssertEqual(transport.complicationTransfers.count, 1)
        XCTAssertEqual(decoded(transport.contexts.last?["complication"]), two())

        transport.isActivated = false
        br.signedOut()
        XCTAssertNil(transport.messages.last)
        transport.completeActivation()
        XCTAssertEqual(transport.messages.last?["type"] as? String, "signOut")
        XCTAssertEqual(transport.complicationTransfers.last?["type"] as? String, "signOut")
    }

    func testTheSystemTransportFlushesOnActivationDidComplete() throws {
        let path = #filePath.replacingOccurrences(of: "LullTests/WatchComplicationPushTests.swift", with: "Lull/Watch/PhoneWatchBridge.swift")
        let src = try String(contentsOfFile: path, encoding: .utf8)
        let start = try XCTUnwrap(src.range(of: "activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {"))
        XCTAssertTrue(src[start.upperBound...].prefix(200).contains("self.onActivated?()"))
    }

    func testScheduledPublishesCoalesce() async {
        let br = bridge()
        br.scheduleComplication(); br.scheduleComplication(); br.scheduleComplication()
        await br.settleComplication()
        XCTAssertEqual(transport.complicationTransfers.count, 1)
    }

    func testNoTokenOrSecretInEitherChannel() async throws {
        let br = bridge()
        await br.handle(["type": "requestAuth"])   // a token minted and sent in its own message
        br.publishComplication(); br.publishHints()
        let token = try XCTUnwrap(api.lastWatchToken)
        let channels: [[String: Any]] = transport.contexts + transport.complicationTransfers
        XCTAssertFalse(channels.isEmpty)
        for c in channels {
            XCTAssertFalse(c.keys.contains { $0.lowercased().contains("token") })
            var texts = c.values.map { "\($0)" }
            if let d = (c["complication"] ?? c["payload"]) as? Data { texts.append(String(data: d, encoding: .utf8) ?? "") }
            for t in texts {
                for banned in [token, "lull_dt_", "sk-or-", "birthDate", "2026-05-12", "events", "note"] { XCTAssertFalse(t.contains(banned), banned) }
            }
        }
    }
}
