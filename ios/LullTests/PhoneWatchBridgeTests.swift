import XCTest
@testable import Lull

/// A WatchConnectivity session that records what the bridge sends.
@MainActor final class FakeWatchTransport: WatchTransport {
    var isPaired = true
    var isWatchAppInstalled = true
    var isReachable = true
    var isActivated = true
    var isComplicationEnabled = true
    var watchDirectoryId: String?
    var remainingComplicationUserInfoTransfers = 50
    private(set) var activated = false
    private(set) var messages: [[String: Any]] = []
    private(set) var userInfos: [[String: Any]] = []
    private(set) var contexts: [[String: Any]] = []
    private(set) var complicationTransfers: [[String: Any]] = []
    var onMessage: (([String: Any]) -> Void)?
    var onStateChange: (() -> Void)?
    var onActivated: (() -> Void)?

    func activate() { activated = true }
    func transferCurrentComplicationUserInfo(_ userInfo: [String: Any]) {
        complicationTransfers.append(userInfo)
        remainingComplicationUserInfoTransfers -= 1
    }
    /// The session finishes activating (`activationDidCompleteWith`).
    func completeActivation() { isActivated = true; onActivated?() }
    func sendMessage(_ message: [String: Any]) { messages.append(message) }
    func transferUserInfo(_ userInfo: [String: Any]) { userInfos.append(userInfo) }
    func updateApplicationContext(_ context: [String: Any]) { contexts.append(context) }

    var everythingSent: [[String: Any]] { messages + userInfos + complicationTransfers }
    func deliver(_ message: [String: Any]) { onMessage?(message) }
}

@MainActor final class PhoneWatchBridgeTests: XCTestCase {
    var transport: FakeWatchTransport!
    var api: MockAPIClient!
    var defaults: UserDefaults!
    var signedIn = true

    override func setUp() async throws {
        transport = FakeWatchTransport()
        api = MockAPIClient(clock: { Date() }, seed: false)
        defaults = UserDefaults(suiteName: "lull.test.watch.\(UUID().uuidString)")
        signedIn = true
    }

    /// A Watch whose own key the iPhone already learned (from an earlier `requestAuth`): only such a Watch is provisioned proactively.
    func seedKey(_ dir: String = PhoneWatchBridge.unnamedWatch) {
        defaults.set([dir: "11111111-1111-4111-8111-111111111111"], forKey: PhoneWatchBridge.watchKeysKey)
    }

    func bridge() -> PhoneWatchBridge {
        PhoneWatchBridge(transport: transport, api: api, defaults: defaults, appBuild: "1.1 (7)", isSignedIn: { [unowned self] in signedIn },
                         hints: { PhoneWatchBridge.Hints(activeBabyId: "9b1d2c3e-0000-4000-8000-0000000000a1", lastMl: 130, lastMilk: "formula", lastLocation: "crib") })
    }

    func testRequestAuthMintsOnceAndDeliversTheTokenOverMessage() async {
        let b = bridge(); b.start()
        XCTAssertTrue(transport.activated)
        await b.handle(["type": "requestAuth"])

        XCTAssertEqual(api.watchMints, 1)
        let msg = try? XCTUnwrap(transport.messages.first)
        XCTAssertEqual(msg?["type"] as? String, "watchAuth")
        XCTAssertEqual(msg?["token"] as? String, api.lastWatchToken)
        XCTAssertEqual(msg?["activeBabyId"] as? String, "9b1d2c3e-0000-4000-8000-0000000000a1")
        XCTAssertEqual(msg?["lastMl"] as? Int, 130); XCTAssertEqual(msg?["lastMilk"] as? String, "formula"); XCTAssertEqual(msg?["lastLocation"] as? String, "crib")
        XCTAssertNil(msg?["apiBaseURL"], "the Watch pins its own base URL")
        XCTAssertTrue(transport.userInfos.isEmpty)
    }

    func testFallsBackToTransferUserInfoWhenTheWatchIsNotReachable() async {
        transport.isReachable = false
        let b = bridge()
        await b.handle(["type": "requestAuth"])
        XCTAssertTrue(transport.messages.isEmpty)
        XCTAssertEqual(transport.userInfos.first?["type"] as? String, "watchAuth")
        XCTAssertEqual(transport.userInfos.first?["token"] as? String, api.lastWatchToken)
    }

    func testTheTokenNeverGoesIntoTheApplicationContext() async {
        let b = bridge()
        await b.handle(["type": "requestAuth"])
        b.publishHints()
        let token = api.lastWatchToken ?? "none"
        XCTAssertFalse(transport.contexts.isEmpty)
        for c in transport.contexts {
            XCTAssertFalse(c.keys.contains { $0.lowercased().contains("token") })
            XCTAssertFalse(c.values.contains { "\($0)".contains(token) || "\($0)".contains("lull_dt_") })
            XCTAssertEqual(Set(c.keys), ["activeBabyId", "lastMl", "lastMilk", "lastLocation", "signedIn", "snapshotUpdatedAt", "volumeUnit"])
            XCTAssertEqual(c["signedIn"] as? Bool, true)
        }
    }

    func testDoesNotMintAgainAfterAuthAck() async {
        seedKey()
        let b = bridge()
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 1)
        await b.handle(["type": "authAck"])
        XCTAssertTrue(b.watchProvisionedAck)

        await b.provisionIfNeeded()
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 1, "routine launches never re-mint")
        // a new bridge (the next launch) reads the same flag
        await bridge().provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 1)
    }

    func testWithoutAnAckTheNextLaunchProvisionsAgain() async {
        seedKey()
        let b = bridge()
        await b.provisionIfNeeded()
        await bridge().provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 2)
    }

    func testNoMintWithoutAPairedWatchWithTheAppOrWithoutASignIn() async {
        seedKey()
        transport.isPaired = false
        await bridge().provisionIfNeeded()
        transport.isPaired = true; transport.isWatchAppInstalled = false
        await bridge().provisionIfNeeded()
        transport.isWatchAppInstalled = true; signedIn = false
        await bridge().provisionIfNeeded()
        await bridge().handle(["type": "requestAuth"])
        XCTAssertEqual(api.watchMints, 0)
        XCTAssertTrue(transport.everythingSent.isEmpty)
    }

    func testAFailedMintSendsNothingAndKeepsTheFlagClear() async {
        api.failOnce["mintWatchToken"] = .offline
        let b = bridge()
        await b.handle(["type": "requestAuth"])
        XCTAssertTrue(transport.everythingSent.isEmpty)
        XCTAssertFalse(b.watchProvisionedAck)
        await b.handle(["type": "requestAuth"])
        XCTAssertEqual(transport.messages.count, 1)
    }

    func testSignOutTellsTheWatchAndClearsTheAck() async {
        seedKey()
        let b = bridge()
        await b.handle(["type": "requestAuth"]); await b.handle(["type": "authAck"])
        b.signedOut()
        XCTAssertEqual(transport.messages.last?["type"] as? String, "signOut")
        XCTAssertEqual(transport.contexts.last?["signedIn"] as? Bool, false)
        XCTAssertFalse(b.watchProvisionedAck)
        XCTAssertNil(transport.contexts.last?["activeBabyId"], "nothing about the baby once signed out")
        // a later sign-in provisions again (once the Watch's key is learned again)
        seedKey()
        await bridge().provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 2)
    }

    func testSignOutUsesUserInfoWhenTheWatchIsAway() {
        transport.isReachable = false
        bridge().signedOut()
        XCTAssertEqual(transport.userInfos.last?["type"] as? String, "signOut")
    }

    func testInboundMessagesAreHandledFromTheTransport() async throws {
        let b = bridge(); b.start()
        transport.deliver(["type": "requestAuth"])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(api.watchMints, 1)
    }

    // MARK: Proactive mint once, revoke on unpair

    func testProactiveProvisioningMintsOnlyOncePerLaunchWithoutAnAck() async {
        seedKey()
        let b = bridge()
        await b.provisionIfNeeded()
        await b.provisionIfNeeded()
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 1, "a sync that repeats must not burn the 10 an hour cap")
    }

    func testAnExplicitRequestAuthStillMintsAfterAProactiveAttempt() async {
        seedKey()
        let b = bridge()
        await b.provisionIfNeeded()
        await b.handle(["type": "requestAuth"])
        XCTAssertEqual(api.watchMints, 2)
    }

    func testAnAttemptWithNoPairedWatchDoesNotUseUpTheProactiveMint() async {
        seedKey()
        transport.isWatchAppInstalled = false
        let b = bridge()
        await b.provisionIfNeeded()
        transport.isWatchAppInstalled = true
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 1)
    }

    func testUnpairingClearsFlagsWithoutABlanketRevokeAndRePairProvisionsAgain() async {
        seedKey()
        let b = bridge()
        await b.provisionIfNeeded(); await b.handle(["type": "authAck"])
        XCTAssertTrue(b.watchProvisionedAck)

        await b.watchStateChanged(isPaired: false, isWatchAppInstalled: true)
        XCTAssertEqual(api.watchRevokes, 0, "never a blanket revoke: the person's other Watches stay")
        XCTAssertFalse(b.watchProvisionedAck)

        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 2)
    }

    func testUninstallingTheWatchAppWithAnUnknownKeyDoesNotBlanketRevoke() async {
        let b = bridge()
        await b.handle(["type": "requestAuth"])   // a legacy Watch: minted key-less, its key unknown
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: false)
        XCTAssertEqual(api.watchRevokes, 0, "a Watch whose own key is unknown is never revoked by a blanket DELETE")
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 1, "and it is never proactively minted key-less")
    }

    func testAStateChangeBeforeAnyProvisioningRevokesNothing() async {
        await bridge().watchStateChanged(isPaired: false, isWatchAppInstalled: false)
        XCTAssertEqual(api.watchRevokes, 0)
    }

    func testTransportStateChangesReachTheBridge() async throws {
        let b = bridge(); b.start()
        await b.handle(["type": "requestAuth", "watchKey": keyA])
        transport.isWatchAppInstalled = false
        transport.onStateChange?()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(api.watchRevokeKeys, [keyA])
    }

    // MARK: HTTP

    func testHTTPMintPostsAppBuildAndReadsTheToken() async throws {
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (201, #"{"token":"lull_dt_abc","device":{"id":"d","platform":"watch"}}"#) }
        let cfg = URLSessionConfiguration.ephemeral; cfg.protocolClasses = [HTTPStub.self]
        let c = HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "lull_dt_phone" }, appBuild: "1.1 (7)")
        let token = try await c.mintWatchToken(appBuild: "1.1 (7)", watchKey: nil)
        XCTAssertEqual(token, "lull_dt_abc")
        let r = try XCTUnwrap(HTTPStub.requests.first)
        XCTAssertEqual(r.request.httpMethod, "POST"); XCTAssertEqual(r.request.url?.path, "/api/device/watch")
        XCTAssertNil(r.request.value(forHTTPHeaderField: BabyScope.header))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: r.body) as? [String: Any])
        XCTAssertEqual(body["appBuild"] as? String, "1.1 (7)")

        try await c.revokeWatchToken(watchKey: nil)
        XCTAssertEqual(HTTPStub.requests.last?.request.httpMethod, "DELETE")
        XCTAssertEqual(HTTPStub.requests.last?.request.url?.path, "/api/device/watch")
        XCTAssertNil(HTTPStub.requests.last?.request.url?.query)
        XCTAssertNil(body["watchKey"], "a legacy mint sends no watchKey")
    }

    func testHTTPMintAndRevokeCarryTheWatchKey() async throws {
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (201, #"{"token":"lull_dt_abc","device":{"id":"d","platform":"watch"}}"#) }
        let cfg = URLSessionConfiguration.ephemeral; cfg.protocolClasses = [HTTPStub.self]
        let c = HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "lull_dt_phone" }, appBuild: "1.1 (7)")
        _ = try await c.mintWatchToken(appBuild: "1.1 (7)", watchKey: keyA)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(HTTPStub.requests.first).body) as? [String: Any])
        XCTAssertEqual(body["watchKey"] as? String, keyA)
        HTTPStub.respond = { _, _ in (204, "") }
        try await c.revokeWatchToken(watchKey: keyA)
        XCTAssertEqual(HTTPStub.requests.last?.request.httpMethod, "DELETE")
        XCTAssertEqual(HTTPStub.requests.last?.request.url?.query, "watchKey=\(keyA)")
    }

    // MARK: Several Watches (LUL-43)

    func samplePayload() -> ComplicationPayload {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let id = "9b1d2c3e-0000-4000-8000-0000000000a1"
        let face = ComplicationSnapshot(phaseIcon: "moon.zzz.fill", targetDate: now, phaseLabel: "Nap soon", updatedAt: now, tint: .asleep, trackStart: now, trackEnd: now.addingTimeInterval(1800))
        return ComplicationPayload(activeBabyId: id, updatedAt: now, babies: [ComplicationBabyEntry(id: id, name: "Theo", snapshot: face)])
    }

    let keyA = "11111111-1111-4111-8111-111111111111"
    let keyB = "22222222-2222-4222-8222-222222222222"

    func testSwitchingWatchesClearsThePushedPayloadAndRePushesAndProvisionsTheNewWatch() async throws {
        transport.watchDirectoryId = "dirA"
        let payload = samplePayload()
        let b = PhoneWatchBridge(transport: transport, api: api, defaults: defaults, appBuild: "1.1 (7)", isSignedIn: { [unowned self] in signedIn },
                                 hints: { PhoneWatchBridge.Hints(activeBabyId: nil, lastMl: 130, lastMilk: "formula", lastLocation: "crib") },
                                 complication: { payload })
        b.start()
        b.publishComplication()
        XCTAssertNotNil(b.lastPushedPayload)
        await b.handle(["type": "requestAuth", "watchKey": keyA]); await b.handle(["type": "authAck", "watchKey": keyA])
        let contextsBefore = transport.contexts.count
        let mintsBefore = api.watchMints

        transport.watchDirectoryId = "dirB"
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(b.activeWatchDirectoryId, "dirB")
        XCTAssertGreaterThan(transport.contexts.count, contextsBefore, "the new Watch gets the context again")
        XCTAssertNotNil(b.lastPushedPayload, "the payload is pushed again for the new Watch, not skipped as unchanged")
        XCTAssertEqual(api.watchMints, mintsBefore, "B has not spoken yet: nothing is minted for it (never key-less, never the directory id)")
        XCTAssertFalse(api.watchMintKeys.dropFirst().contains { $0 == nil })
        await b.handle(["type": "requestAuth", "watchKey": keyB])
        XCTAssertEqual(api.watchMintKeys.last!, keyB, "B asks with its own key and gets exactly that")
    }

    func testTheDirectoryIdIsNeverUsedAsTheWatchKey() async throws {
        transport.watchDirectoryId = "dirA"
        let b = bridge(); b.start()
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 0, "never a proactive key-less mint: an unknown Watch asks for itself")
        await b.handle(["type": "requestAuth"])   // a legacy Watch
        await b.handle(["type": "authAck"])
        XCTAssertEqual(api.watchMintKeys.count, 1)
        XCTAssertTrue(api.watchMintKeys.allSatisfy { $0 == nil })
        XCTAssertTrue(b.watchKeyByDirectory.isEmpty, "no key is bound to a key-less Watch")
        for m in transport.everythingSent { XCTAssertNil(m["watchKey"], "a legacy Watch gets no watchKey echoed") }
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: false)
        XCTAssertTrue(api.watchRevokeKeys.isEmpty)
    }

    func testRequestAuthWithAWatchKeyMintsForItAndEchoesIt() async {
        transport.watchDirectoryId = "dirA"
        let b = bridge()
        await b.handle(["type": "requestAuth", "watchKey": keyA.uppercased()])
        XCTAssertEqual(api.watchMintKeys, [keyA])
        XCTAssertEqual(transport.messages.first?["watchKey"] as? String, keyA)
        XCTAssertEqual(b.watchKeyByDirectory["dirA"], keyA)
        // a later proactive mint for that Watch reuses its own key
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMintKeys, [keyA, keyA])
    }

    func testAMalformedWatchKeyIsIgnored() async {
        let b = bridge()
        await b.handle(["type": "requestAuth", "watchKey": "dirA"])
        await b.handle(["type": "authAck", "watchKey": 7])
        XCTAssertEqual(api.watchMints, 0)
        XCTAssertTrue(b.ackedWatchIds.isEmpty)
    }

    func testEachWatchHasItsOwnAck() async {
        transport.watchDirectoryId = "dirA"
        let b = bridge(); b.start()
        await b.handle(["type": "requestAuth", "watchKey": keyA]); await b.handle(["type": "authAck", "watchKey": keyA])
        XCTAssertTrue(b.watchProvisionedAck)
        transport.watchDirectoryId = "dirB"
        XCTAssertFalse(b.watchProvisionedAck, "A's ack does not cover B")
        await b.handle(["type": "requestAuth", "watchKey": keyB])
        XCTAssertEqual(api.watchMintKeys, [keyA, keyB])
        await b.handle(["type": "authAck", "watchKey": keyB])
        XCTAssertTrue(b.watchProvisionedAck)
        await b.provisionIfNeeded()
        transport.watchDirectoryId = "dirA"
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 2, "both stay acked")
    }

    // MARK: Review fixes (B1, N1, N2)

    func testSwitchingToAnUnknownWatchNeverMintsKeyLessAndKeepsTheFirstWatch() async throws {
        transport.watchDirectoryId = "dirA"
        let b = bridge(); b.start()
        await b.handle(["type": "requestAuth", "watchKey": keyA]); await b.handle(["type": "authAck", "watchKey": keyA])
        transport.watchDirectoryId = "dirB"
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        try await Task.sleep(for: .milliseconds(100))
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMintKeys, [keyA], "zero key-less mints")
        await b.handle(["type": "requestAuth", "watchKey": keyB])
        XCTAssertEqual(api.watchMintKeys, [keyA, keyB])
        XCTAssertEqual(b.watchKeyByDirectory, ["dirA": keyA, "dirB": keyB])
    }

    func testAnAuthAckNeverBindsAKeyToAKeyLessMint() async {
        transport.watchDirectoryId = "dirA"
        let b = bridge(); b.start()
        await b.handle(["type": "requestAuth"])   // minted key-less
        await b.handle(["type": "authAck", "watchKey": keyA])
        XCTAssertTrue(b.watchKeyByDirectory.isEmpty)
        XCTAssertFalse(b.ackedWatchIds.contains(keyA))
        XCTAssertTrue(b.ackedWatchIds.contains("dirA"))
    }

    func testASwitchThroughATransientNilDirectoryStillRePushes() async throws {
        transport.watchDirectoryId = "dirA"
        let payload = samplePayload()
        let b = PhoneWatchBridge(transport: transport, api: api, defaults: defaults, appBuild: "1.1 (7)", isSignedIn: { [unowned self] in signedIn },
                                 hints: { PhoneWatchBridge.Hints(activeBabyId: nil, lastMl: 130, lastMilk: "formula", lastLocation: "crib") },
                                 complication: { payload })
        b.start()
        b.publishComplication()
        transport.watchDirectoryId = nil
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        let contexts = transport.contexts.count
        transport.watchDirectoryId = "dirB"
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        XCTAssertGreaterThan(transport.contexts.count, contexts, "A -> nil -> B re-pushes for B")
        XCTAssertEqual(b.activeWatchDirectoryId, "dirB")
        // A -> nil -> A is not a switch
        transport.watchDirectoryId = nil
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        transport.watchDirectoryId = "dirB"
        let again = transport.contexts.count
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        XCTAssertEqual(transport.contexts.count, again)
    }

    func testAFailedScopedRevokeKeepsTheStateForARetry() async {
        transport.watchDirectoryId = "dirA"
        let b = bridge(); b.start()
        await b.handle(["type": "requestAuth", "watchKey": keyA]); await b.handle(["type": "authAck", "watchKey": keyA])
        transport.isWatchAppInstalled = false
        api.failOnce["revokeWatchToken"] = .offline
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: false)
        XCTAssertEqual(b.watchKeyByDirectory["dirA"], keyA)
        XCTAssertTrue(b.ackedWatchIds.contains("dirA"))
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: false)
        XCTAssertEqual(api.watchRevokeKeys, [keyA], "the failed attempt was not recorded; the retry succeeded")
        XCTAssertTrue(b.watchKeyByDirectory.isEmpty)
        XCTAssertFalse(b.ackedWatchIds.contains("dirA"))
    }

    func testAPairedWatchWithoutLullIsRevokedByItsOwnKeyOnly() async {
        transport.watchDirectoryId = "dirA"
        let b = bridge(); b.start()
        await b.handle(["type": "requestAuth", "watchKey": keyA]); await b.handle(["type": "authAck", "watchKey": keyA])
        transport.watchDirectoryId = "dirB"
        await b.handle(["type": "requestAuth", "watchKey": keyB]); await b.handle(["type": "authAck", "watchKey": keyB])
        // Watch B loses its Lull app: only B's key goes, A stays acked and mapped
        transport.isWatchAppInstalled = false
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: false)
        XCTAssertEqual(api.watchRevokeKeys, [keyB])
        XCTAssertEqual(b.watchKeyByDirectory, ["dirA": keyA])
        XCTAssertTrue(b.ackedWatchIds.contains("dirA"))
        XCTAssertFalse(b.ackedWatchIds.contains("dirB"))
    }

    func testSwitchingToAWatchWithoutLullNeverBlanketRevokes() async throws {
        transport.watchDirectoryId = "dirA"
        let b = bridge(); b.start()
        await b.handle(["type": "requestAuth", "watchKey": keyA]); await b.handle(["type": "authAck", "watchKey": keyA])
        transport.watchDirectoryId = "dirB"; transport.isWatchAppInstalled = false
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(api.watchRevokeKeys.isEmpty, "B was never provisioned and has no known key: nothing is revoked, least of all A")
        XCTAssertTrue(b.ackedWatchIds.contains("dirA"))
    }

    func testSignedOutClearsEveryPerWatchField() async throws {
        transport.watchDirectoryId = "dirA"
        defaults.set(true, forKey: PhoneWatchBridge.ackKey)
        let payload = samplePayload()
        let b = PhoneWatchBridge(transport: transport, api: api, defaults: defaults, appBuild: "1.1 (7)", isSignedIn: { [unowned self] in signedIn },
                                 hints: { PhoneWatchBridge.Hints(activeBabyId: nil, lastMl: 130, lastMilk: "formula", lastLocation: "crib") },
                                 complication: { payload })
        b.start()
        b.publishComplication()
        await b.handle(["type": "requestAuth", "watchKey": keyA]); await b.handle(["type": "authAck", "watchKey": keyA])
        XCTAssertFalse(b.ackedWatchIds.isEmpty); XCTAssertFalse(b.watchKeyByDirectory.isEmpty)
        XCTAssertNotNil(b.lastPushedPayload); XCTAssertNotNil(b.activeWatchDirectoryId)

        b.signedOut()
        XCTAssertTrue(b.ackedWatchIds.isEmpty)
        XCTAssertTrue(b.watchKeyByDirectory.isEmpty)
        XCTAssertFalse(defaults.bool(forKey: PhoneWatchBridge.ackKey))
        XCTAssertNil(b.lastPushedPayload)
        XCTAssertNil(b.activeWatchDirectoryId)
        XCTAssertEqual(transport.messages.last?["type"] as? String, "signOut")
        // proactive attempts are cleared too: the next sign-in provisions again
        signedIn = true
        seedKey("dirA")
        let mints = api.watchMints
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, mints + 1, "cleared acks and proactive attempts: the next sign-in provisions again")
    }

    func testAPreLul43AckIsAdoptedByTheFirstWatchSeen() async {
        defaults.set(true, forKey: PhoneWatchBridge.ackKey)
        transport.watchDirectoryId = "dirA"
        let b = bridge(); b.start()
        seedKey("dirA")
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 0)
        XCTAssertTrue(b.ackedWatchIds.contains("dirA"))
    }
}
