import XCTest
import SwiftData
@testable import Lull

/// First-party funnel telemetry: an unlinked random id, a closed event list, silent failure, and off in debug and mock builds.
@MainActor final class TelemetryTests: XCTestCase {
    var defaults: UserDefaults!
    var sent: [TelemetryPayload] = []
    var containers: [ModelContainer] = []
    let clockNow = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "lull.telemetry.\(UUID().uuidString)")!
        sent = []
    }

    func makeTelemetry(enabled: Bool = true, fail: Bool = false) -> Telemetry {
        Telemetry(defaults: defaults, enabled: enabled, appVersion: "1.0 (28)", osVersion: "iOS 26.2") { [weak self] payload in
            if fail { throw APIError.offline }
            self?.sent.append(payload)
        }
    }

    func json(_ payload: TelemetryPayload) throws -> [String: Any] {
        let data = try LullJSON.encoder.encode(payload)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: The anonymous id

    func testAnonIdIsAPersistedLowercaseUUIDv4() {
        let t = makeTelemetry()
        let id = t.anonId
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(id, id.lowercased())
        XCTAssertEqual(Array(id)[14], "4", "version 4")
        XCTAssertEqual(makeTelemetry().anonId, id, "the same id across launches")
    }

    func testRotateMakesANewIdAndClearsTheFirstEventFlag() async {
        let t = makeTelemetry()
        let before = t.anonId
        t.trackFirstEvent(type: EventKind.sleep, source: "tap", onboarding: false)
        await t.drain()
        t.rotate()
        XCTAssertNotEqual(t.anonId, before)
        t.trackFirstEvent(type: EventKind.diaper, source: "tap", onboarding: false)
        await t.drain()
        XCTAssertEqual(sent.map(\.event), ["first_event_logged", "first_event_logged"])
        XCTAssertEqual(sent[1].anonId, t.anonId)
    }

    func testSignOutAndAccountDeletionRotateTheId() async throws {
        for delete in [false, true] {
            let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
            let c = try LullSchema.container(inMemory: true); containers.append(c)
            let session = SessionStore(useKeychain: false); session.token = "t1"
            let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow })
            let t = makeTelemetry()
            store.telemetry = t
            let before = t.anonId
            let result = await store.endSession(deleteAccount: delete, force: true)
            XCTAssertEqual(result, .done)
            XCTAssertNotEqual(t.anonId, before, delete ? "account deletion" : "sign-out")
        }
    }

    // MARK: The closed list

    func testEventsEncodeToTheServerTaxonomy() throws {
        let cases: [(TelemetryEvent, String, [String: AnyHashable])] = [
            (.signInCompleted(source: .joinInvite, isNewFamily: false), "sign_in_completed", ["source": "join_invite", "is_new_family": false]),
            (.onboardingStarted, "onboarding_started", ["step": "baby"]),
            (.babyAdded(source: .addBaby), "baby_added", ["source": "add_baby"]),
            (.paywallViewed(source: .chat, period: .monthly), "paywall_viewed", ["source": "chat", "billing_period": "monthly"]),
            (.paywallPlanTapped(source: .home, tier: .free, period: nil), "paywall_plan_tapped", ["source": "home", "tier": "free"]),
            (.paywallPlanTapped(source: .settings, tier: .pro, period: .annual), "paywall_plan_tapped",
             ["source": "settings", "tier": "pro", "billing_period": "annual"]),
            (.purchaseStarted(source: .onboarding, tier: .byok, period: .annual), "purchase_started",
             ["source": "onboarding", "tier": "byok", "billing_period": "annual"]),
            (.purchaseCompleted(source: .home, tier: .standard, period: .monthly, isTrial: true), "purchase_completed",
             ["source": "home", "tier": "standard", "billing_period": "monthly", "is_trial": true]),
            (.purchaseCancelled(source: .chat, tier: .pro, period: .monthly, reason: .failed), "purchase_cancelled",
             ["source": "chat", "tier": "pro", "billing_period": "monthly", "reason": "failed"]),
            (.firstEventLogged(type: .feedBottle, source: .widget), "first_event_logged", ["event_type": "feed_bottle", "source": "widget"]),
            (.qrInviteShared(method: .qrDisplayed), "qr_invite_shared", ["method": "qr_displayed"]),
            (.ratingPromptShown, "rating_prompt_shown", [:]),
        ]
        let t = makeTelemetry()
        for (event, name, properties) in cases {
            let o = try json(t.payload(for: event))
            XCTAssertEqual(o["event"] as? String, name)
            XCTAssertEqual(o["anonId"] as? String, t.anonId)
            XCTAssertEqual(o["appVersion"] as? String, "1.0 (28)")
            XCTAssertEqual(o["osVersion"] as? String, "iOS 26.2")
            XCTAssertEqual(Set(o.keys), ["anonId", "event", "properties", "appVersion", "osVersion"], name)
            let p = try XCTUnwrap(o["properties"] as? [String: Any])
            XCTAssertEqual(Set(p.keys), Set(properties.keys), name)
            for (k, v) in properties {
                if let b = v as? Bool { XCTAssertEqual(p[k] as? Bool, b, "\(name).\(k)") } else { XCTAssertEqual(p[k] as? String, v as? String, "\(name).\(k)") }
            }
        }
    }

    /// LUL-8: `rating_prompt_shown` carries no properties at all (`server/lib/telemetry.ts`: `event("rating_prompt_shown", {})`).
    func testRatingPromptShownHasAnEmptyPropertiesObject() throws {
        let t = makeTelemetry()
        XCTAssertEqual(TelemetryEvent.ratingPromptShown.name, "rating_prompt_shown")
        XCTAssertEqual(TelemetryEvent.ratingPromptShown.properties, [:])
        let o = try json(t.payload(for: .ratingPromptShown))
        XCTAssertEqual(o["event"] as? String, "rating_prompt_shown")
        let p = try XCTUnwrap(o["properties"] as? [String: Any], "properties is an object, not null")
        XCTAssertTrue(p.isEmpty)
    }

    /// LUL-8: Settings → About → "Rate Lull on the App Store" opens the write-review page.
    func testWriteReviewURL() {
        XCTAssertEqual(BillingCopy.writeReviewURL.absoluteString, "https://apps.apple.com/app/id6844405353?action=write-review")
    }

    func testVersionsThatDoNotMatchTheServerPatternAreLeftOut() throws {
        let t = Telemetry(defaults: defaults, enabled: true, appVersion: "1.0; DROP", osVersion: "watchOS 12") { _ in }
        let o = try json(t.payload(for: .onboardingStarted))
        XCTAssertNil(o["appVersion"])
        XCTAssertNil(o["osVersion"])
    }

    // MARK: Off switches and failure

    func testDisabledInDebugUnlessTheTestSwitchAndAlwaysInMock() {
        XCTAssertFalse(Telemetry.isEnabled(debug: true, isMock: false, environment: [:]))
        XCTAssertTrue(Telemetry.isEnabled(debug: true, isMock: false, environment: ["LULL_TELEMETRY_TEST": "1"]))
        XCTAssertFalse(Telemetry.isEnabled(debug: true, isMock: true, environment: ["LULL_TELEMETRY_TEST": "1"]))
        XCTAssertTrue(Telemetry.isEnabled(debug: false, isMock: false, environment: [:]))
        XCTAssertFalse(Telemetry.isEnabled(debug: false, isMock: true, environment: [:]))
    }

    func testADisabledClientSendsNothing() async {
        let t = makeTelemetry(enabled: false)
        t.track(.onboardingStarted)
        await t.drain()
        XCTAssertEqual(sent, [])
    }

    func testAFailedSendIsDroppedSilently() async {
        let t = makeTelemetry(fail: true)
        t.track(.onboardingStarted)
        await t.drain()
        XCTAssertEqual(sent, [])
        t.track(.qrInviteShared(method: .shareLink))   // still works after a failure
        await t.drain()
    }

    func testTheMockClientSendsNothing() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        try await mock.sendTelemetry(makeTelemetry().payload(for: .onboardingStarted))
    }

    func testTheHTTPClientPostsOnlyTheBodyWithAShortTimeout() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HTTPStub.self]
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (204, "") }
        let api = HTTPAPIClient(base: URL(string: "https://lull.test/api")!, session: URLSession(configuration: config),
                                tokenProvider: { "tok" }, deviceProvider: { "apns-token" })
        let payload = makeTelemetry().payload(for: .onboardingStarted)
        try await BabyScope.$current.withValue("b2") { try await api.sendTelemetry(payload) }
        let (req, body) = try XCTUnwrap(HTTPStub.requests.first)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/api/telemetry")
        XCTAssertEqual(req.timeoutInterval, 5)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertNil(req.value(forHTTPHeaderField: "X-Lull-Device"), "no device id travels with an event")
        XCTAssertNil(req.value(forHTTPHeaderField: BabyScope.header), "no baby id travels with an event")
        let o = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(o["event"] as? String, "onboarding_started")
    }

    // MARK: The first logged event

    func testFirstEventIsSentOnceSkipsDecisionsAndMapsSources() async {
        let t = makeTelemetry()
        t.trackFirstEvent(type: EventKind.decision, source: "tap", onboarding: false)
        await t.drain()
        XCTAssertEqual(sent, [], "a decision is not a logged event")
        t.trackFirstEvent(type: EventKind.sleep, source: "tap", onboarding: true)
        t.trackFirstEvent(type: EventKind.diaper, source: "tap", onboarding: false)
        await t.drain()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.properties, ["event_type": .string("sleep"), "source": .string("onboarding")])

        let sources: [(String, String)] = [("tap", "tap"), ("model", "chat"), ("chat", "chat"), ("widget", "widget"), ("siri", "widget"), ("watch", "widget")]
        for (raw, expected) in sources {
            t.rotate(); sent = []
            t.trackFirstEvent(type: EventKind.bottle, source: raw, onboarding: false)
            await t.drain()
            XCTAssertEqual(sent.first?.properties["source"], .string(expected), raw)
        }
    }

    func testTheStoreReportsTheFirstLoggedEvent() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow })
        let t = makeTelemetry()
        store.telemetry = t
        store.log(EventKind.diaper)
        store.log(EventKind.sleep)
        await t.drain()
        XCTAssertEqual(sent.map(\.event), ["first_event_logged"])
        XCTAssertEqual(sent.first?.properties["event_type"], .string("diaper"))
    }

    func testAnEventWrittenByChatCountsAsTheFirstEventFromChat() async throws {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        let c = try LullSchema.container(inMemory: true); containers.append(c)
        let session = SessionStore(useKeychain: false); session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow })
        let t = makeTelemetry()
        store.telemetry = t
        var gone = EventDTO(type: EventKind.sleep, start: clockNow, end: nil, payload: [:], source: "model", updatedAt: clockNow)
        gone.deletedAt = clockNow
        let decision = EventDTO(type: EventKind.decision, start: clockNow, end: nil, payload: [:], source: "model", updatedAt: clockNow)
        store.receive(turn: ChatTurn(messages: [], update: nil, events: [gone, decision], suggestion: nil))
        await t.drain()
        XCTAssertEqual(sent, [], "a deleted event and a decision are not a first logged event")

        let feed = EventDTO(type: EventKind.bottle, start: clockNow, end: nil, payload: [:], source: "model", updatedAt: clockNow)
        store.receive(turn: ChatTurn(messages: [], update: nil, events: [feed], suggestion: nil))
        store.receive(turn: ChatTurn(messages: [], update: nil, events: [feed], suggestion: nil))
        await t.drain()
        XCTAssertEqual(sent.map(\.event), ["first_event_logged"])
        XCTAssertEqual(sent.first?.properties, ["event_type": .string("feed_bottle"), "source": .string("chat")])
    }

    // MARK: Purchases

    func testPurchaseReportsStartedAndCompletedWithItsSource() async {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.billingStatusValue = .free
        let manager = BillingManager(api: mock, backend: MockStoreKitBackend())
        let t = makeTelemetry(); manager.telemetry = t
        let ok = await manager.purchase(tier: .standard, cadence: .annual, source: .home)
        await t.drain()
        XCTAssertTrue(ok)
        XCTAssertEqual(sent.map(\.event), ["purchase_started", "purchase_completed"])
        XCTAssertEqual(sent.last?.properties, ["source": .string("home"), "tier": .string("standard"),
                                               "billing_period": .string("annual"), "is_trial": .bool(true)])
    }

    func testPurchaseReportsCancelledWithAReason() async {
        let cases: [(MockStoreKitBackend, String?, String)] = [
            ({ let b = MockStoreKitBackend(); b.purchaseCancelled = true; return b }(), nil, "user_cancelled"),
            ({ let b = MockStoreKitBackend(); b.purchasePending = true; return b }(), nil, "pending"),
            (MockStoreKitBackend(), "billingSync", "failed"),
        ]
        for (backend, failing, reason) in cases {
            sent = []
            let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
            mock.billingStatusValue = .free
            if let failing { mock.failOnce[failing] = .server(503, "{}") }
            let manager = BillingManager(api: mock, backend: backend)
            let t = makeTelemetry(); manager.telemetry = t
            let ok = await manager.purchase(tier: .pro, cadence: .monthly, source: .settings)
            await t.drain()
            XCTAssertFalse(ok)
            XCTAssertEqual(sent.map(\.event), ["purchase_started", "purchase_cancelled"], reason)
            XCTAssertEqual(sent.last?.properties["reason"], .string(reason))
            XCTAssertEqual(sent.last?.properties["source"], .string("settings"))
        }
    }
}
