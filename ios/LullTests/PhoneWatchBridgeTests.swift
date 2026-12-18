import XCTest
@testable import Lull

/// A WatchConnectivity session that records what the bridge sends.
@MainActor final class FakeWatchTransport: WatchTransport {
    var isPaired = true
    var isWatchAppInstalled = true
    var isReachable = true
    var isActivated = true
    var isComplicationEnabled = true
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
        let b = bridge()
        await b.provisionIfNeeded()
        await bridge().provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 2)
    }

    func testNoMintWithoutAPairedWatchWithTheAppOrWithoutASignIn() async {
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
        let b = bridge()
        await b.handle(["type": "requestAuth"]); await b.handle(["type": "authAck"])
        b.signedOut()
        XCTAssertEqual(transport.messages.last?["type"] as? String, "signOut")
        XCTAssertEqual(transport.contexts.last?["signedIn"] as? Bool, false)
        XCTAssertFalse(b.watchProvisionedAck)
        XCTAssertNil(transport.contexts.last?["activeBabyId"], "nothing about the baby once signed out")
        // a later sign-in provisions again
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
        let b = bridge()
        await b.provisionIfNeeded()
        await b.provisionIfNeeded()
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 1, "a sync that repeats must not burn the 10 an hour cap")
    }

    func testAnExplicitRequestAuthStillMintsAfterAProactiveAttempt() async {
        let b = bridge()
        await b.provisionIfNeeded()
        await b.handle(["type": "requestAuth"])
        XCTAssertEqual(api.watchMints, 2)
    }

    func testAnAttemptWithNoPairedWatchDoesNotUseUpTheProactiveMint() async {
        transport.isWatchAppInstalled = false
        let b = bridge()
        await b.provisionIfNeeded()
        transport.isWatchAppInstalled = true
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 1)
    }

    func testUnpairingRevokesOnceClearsFlagsAndRePairProvisionsAgain() async {
        let b = bridge()
        await b.provisionIfNeeded(); await b.handle(["type": "authAck"])
        XCTAssertTrue(b.watchProvisionedAck)

        await b.watchStateChanged(isPaired: false, isWatchAppInstalled: true)
        XCTAssertEqual(api.watchRevokes, 1)
        XCTAssertFalse(b.watchProvisionedAck)
        await b.watchStateChanged(isPaired: false, isWatchAppInstalled: true)
        XCTAssertEqual(api.watchRevokes, 1, "nothing left to revoke")

        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 2)
    }

    func testUninstallingTheWatchAppRevokesToo() async {
        let b = bridge()
        await b.provisionIfNeeded()   // attempted, not yet acknowledged
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: false)
        XCTAssertEqual(api.watchRevokes, 1)
        await b.watchStateChanged(isPaired: true, isWatchAppInstalled: true)
        await b.provisionIfNeeded()
        XCTAssertEqual(api.watchMints, 2)
    }

    func testAStateChangeBeforeAnyProvisioningRevokesNothing() async {
        await bridge().watchStateChanged(isPaired: false, isWatchAppInstalled: false)
        XCTAssertEqual(api.watchRevokes, 0)
    }

    func testTransportStateChangesReachTheBridge() async throws {
        let b = bridge(); b.start()
        await b.provisionIfNeeded()
        transport.isWatchAppInstalled = false
        transport.onStateChange?()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(api.watchRevokes, 1)
    }

    // MARK: HTTP

    func testHTTPMintPostsAppBuildAndReadsTheToken() async throws {
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (201, #"{"token":"lull_dt_abc","device":{"id":"d","platform":"watch"}}"#) }
        let cfg = URLSessionConfiguration.ephemeral; cfg.protocolClasses = [HTTPStub.self]
        let c = HTTPAPIClient(session: URLSession(configuration: cfg), tokenProvider: { "lull_dt_phone" }, appBuild: "1.1 (7)")
        let token = try await c.mintWatchToken(appBuild: "1.1 (7)")
        XCTAssertEqual(token, "lull_dt_abc")
        let r = try XCTUnwrap(HTTPStub.requests.first)
        XCTAssertEqual(r.request.httpMethod, "POST"); XCTAssertEqual(r.request.url?.path, "/api/device/watch")
        XCTAssertNil(r.request.value(forHTTPHeaderField: BabyScope.header))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: r.body) as? [String: Any])
        XCTAssertEqual(body["appBuild"] as? String, "1.1 (7)")

        try await c.revokeWatchToken()
        XCTAssertEqual(HTTPStub.requests.last?.request.httpMethod, "DELETE")
        XCTAssertEqual(HTTPStub.requests.last?.request.url?.path, "/api/device/watch")
    }
}
