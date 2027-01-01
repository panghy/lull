import XCTest
import SwiftData
@testable import Lull

@MainActor final class BillingTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    var clockNow: Date!
    var containers: [ModelContainer] = []

    override func setUp() async throws {
        clockNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 14, minute: 0))!
        HTTPStub.requests = []
        HTTPStub.respond = { _, _ in (200, "{}") }
    }

    func makeStore(api: MockAPIClient? = nil) throws -> (AppStore, MockAPIClient, SessionStore) {
        let mock = api ?? MockAPIClient(clock: { self.clockNow }, seed: true)
        mock.calendar = cal
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let session = SessionStore(useKeychain: false)
        session.token = "t1"
        let store = AppStore(api: mock, context: c.mainContext, session: session, clock: { self.clockNow }, calendar: cal)
        return (store, mock, session)
    }

    // MARK: Dynamic annual savings

    func testAnnualSavingsComputedDynamicallyPerTier() {
        XCTAssertEqual(BillingPricing.annualSavingsPercent(monthlyPrice: Decimal(string: "1.99")!, annualPrice: Decimal(string: "19.99")!), 16)
        XCTAssertEqual(BillingPricing.annualSavingsPercent(monthlyPrice: Decimal(string: "12.99")!, annualPrice: Decimal(string: "119.99")!), 23)
        XCTAssertEqual(BillingPricing.annualSavingsPercent(monthlyPrice: Decimal(string: "24.99")!, annualPrice: Decimal(string: "239.99")!), 20)
        XCTAssertNil(BillingPricing.annualSavingsPercent(monthlyPrice: 0, annualPrice: 10))
        XCTAssertNil(BillingPricing.annualSavingsPercent(monthlyPrice: 10, annualPrice: 120))
    }

    // MARK: DTO decoding

    func testBillingStatusDTODecodesAllServerStates() throws {
        let graceJSON = """
        {
          "tier": "standard",
          "source": "subscription",
          "status": "grace_period",
          "cadence": "annual",
          "productId": "baby.lull.sub.standard.annual",
          "autoRenewProductId": "baby.lull.sub.byok.monthly",
          "currentPeriodEnd": "2027-01-15T14:00:00.000Z",
          "graceExpiresAt": "2026-12-31T14:00:00.000Z",
          "transitionGraceUntil": null,
          "isPayer": true,
          "payerName": "Clement",
          "isComplimentary": false,
          "overrideReason": null,
          "showBillingGraceBanner": true,
          "showTransitionGraceBanner": false,
          "pendingByokKeyNeeded": true,
          "byokKeyNeeded": false,
          "appAccountToken": "6ba7b810-9dad-11d1-80b4-00c04fd430c8",
          "steppedDown": true,
          "environment": "production"
        }
        """
        let s = try LullJSON.decoder.decode(BillingStatusDTO.self, from: Data(graceJSON.utf8))
        XCTAssertEqual(s.tier, .standard)
        XCTAssertEqual(s.source, .subscription)
        XCTAssertEqual(s.status, .gracePeriod)
        XCTAssertEqual(s.cadence, .annual)
        XCTAssertTrue(s.isActive)
        XCTAssertTrue(s.isManaged)
        XCTAssertTrue(s.isPayer)
        XCTAssertTrue(s.showBillingGraceBanner)
        XCTAssertTrue(s.pendingByokKeyNeeded)
        XCTAssertTrue(s.steppedDown)
        XCTAssertEqual(s.appAccountTokenUUID, UUID(uuidString: "6ba7b810-9dad-11d1-80b4-00c04fd430c8"))

        let compJSON = """
        {
          "tier": "pro",
          "source": "override",
          "status": "complimentary",
          "cadence": null,
          "productId": null,
          "autoRenewProductId": null,
          "currentPeriodEnd": null,
          "graceExpiresAt": null,
          "transitionGraceUntil": null,
          "isPayer": false,
          "payerName": null,
          "isComplimentary": true,
          "overrideReason": "founder",
          "showBillingGraceBanner": false,
          "showTransitionGraceBanner": false,
          "pendingByokKeyNeeded": false,
          "byokKeyNeeded": false,
          "appAccountToken": "6ba7b810-9dad-11d1-80b4-00c04fd430c8",
          "steppedDown": false,
          "environment": null
        }
        """
        let comp = try LullJSON.decoder.decode(BillingStatusDTO.self, from: Data(compJSON.utf8))
        XCTAssertEqual(comp.tier, .pro)
        XCTAssertEqual(comp.source, .override)
        XCTAssertEqual(comp.status, .complimentary)
        XCTAssertTrue(comp.isComplimentary)
        XCTAssertEqual(comp.overrideReason, "founder")

        let freeJSON = """
        {
          "tier": "free",
          "source": "free",
          "status": "free",
          "cadence": null,
          "productId": null,
          "autoRenewProductId": null,
          "currentPeriodEnd": null,
          "graceExpiresAt": null,
          "transitionGraceUntil": null,
          "isPayer": false,
          "payerName": null,
          "isComplimentary": false,
          "overrideReason": null,
          "showBillingGraceBanner": false,
          "showTransitionGraceBanner": false,
          "pendingByokKeyNeeded": false,
          "byokKeyNeeded": false,
          "appAccountToken": null,
          "steppedDown": false,
          "environment": null
        }
        """
        let free = try LullJSON.decoder.decode(BillingStatusDTO.self, from: Data(freeJSON.utf8))
        XCTAssertEqual(free.tier, .free)
        XCTAssertTrue(free.isFree)
        XCTAssertFalse(free.isActive)
    }

    func testManagedTierSettingsAndDebugCallDecodeWithNullRedactedFields() throws {
        let settingsJSON = """
        {
          "keyMasked": null,
          "hasOpenRouterKey": false,
          "creditLeftUsd": null,
          "model": null,
          "reasoning": null,
          "todayCostUsd": null,
          "toolSupport": null,
          "shortlist": null,
          "modelListed": null
        }
        """
        let settings = try LullJSON.decoder.decode(SettingsDTO.self, from: Data(settingsJSON.utf8))
        XCTAssertNil(settings.model)
        XCTAssertNil(settings.reasoning)
        XCTAssertEqual(settings.shortlist, [])
        XCTAssertEqual(settings.hasOpenRouterKey, false)

        let callJSON = """
        {
          "id": "call-1",
          "createdAt": "2026-12-15T12:00:00.000Z",
          "purpose": "plan",
          "model": null,
          "reasoning": null,
          "totalTokens": 1200,
          "costUsd": null,
          "latencyMs": 950,
          "outcome": "ok",
          "tools": ["update_plan"],
          "billingMode": "managed"
        }
        """
        let call = try LullJSON.decoder.decode(DebugCall.self, from: Data(callJSON.utf8))
        XCTAssertNil(call.model)
        XCTAssertNil(call.costUsd)
        XCTAssertEqual(call.billingMode, "managed")
        XCTAssertEqual(DebugCallText.tokens(call, locale: Locale(identifier: "en_US")), "1,200 tok · 950 ms · update_plan")
    }

    func testAPIErrorSubscriptionRequiredDistinctFrom409() {
        let subReq = APIError.server(402, #"{"error":{"code":"subscription_required","message":"Subscription required."}}"#)
        let closed = APIError.server(409, #"{"error":{"code":"question_closed","message":"Already answered."}}"#)
        XCTAssertTrue(subReq.isSubscriptionRequired)
        XCTAssertFalse(closed.isSubscriptionRequired)
    }

    // MARK: BillingManager StoreKit 2 + sync

    func testPurchaseForwardsBothJWSAndAppAccountTokenAndFinishesAfterSync() async {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.billingStatusValue = BillingStatusDTO.freeWithToken("6ba7b810-9dad-11d1-80b4-00c04fd430c8")
        let backend = MockStoreKitBackend()
        let manager = BillingManager(api: mock, backend: backend)
        await manager.loadProducts()
        XCTAssertEqual(manager.annualSavingsPercent(for: .byok), 16)
        XCTAssertEqual(manager.annualSavingsPercent(for: .standard), 23)
        XCTAssertEqual(manager.annualSavingsPercent(for: .pro), 20)

        let ok = await manager.purchase(tier: .standard, cadence: .annual)
        XCTAssertTrue(ok)
        XCTAssertEqual(backend.lastPurchaseProductID, BillingProductID.standardAnnual)
        XCTAssertEqual(backend.lastPurchaseAppAccountToken, UUID(uuidString: "6ba7b810-9dad-11d1-80b4-00c04fd430c8"))
        XCTAssertEqual(backend.finishCallCount, 1, "transaction is finished after server sync succeeds")
        XCTAssertEqual(mock.syncBillingCalls.count, 1)
        XCTAssertEqual(mock.syncBillingCalls[0].signedTransactionInfo, "mock-tx-\(BillingProductID.standardAnnual)")
        XCTAssertEqual(mock.syncBillingCalls[0].signedRenewalInfo, "mock-rn-\(BillingProductID.standardAnnual)")
        XCTAssertEqual(manager.tier, .standard)
        XCTAssertTrue(manager.isActive)
    }

    func testPurchaseDoesNotFinishTransactionWhenServerSyncFails() async {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.billingStatusValue = .free
        mock.failOnce["billingSync"] = .server(503, #"{"error":{"code":"billing_verification_unavailable","message":"Try again"}}"#)
        let backend = MockStoreKitBackend()
        let manager = BillingManager(api: mock, backend: backend)

        let ok = await manager.purchase(tier: .standard, cadence: .monthly)
        XCTAssertFalse(ok)
        XCTAssertEqual(backend.finishCallCount, 0, "failed sync keeps transaction unfinished for retry")
        XCTAssertNotNil(manager.error)
    }

    func testPurchaseMapsBillingRefusalsToPlainLanguage() async {
        let cases: [(Int, String, String)] = [
            (403, "family_sharing_not_supported", "Family Sharing"),
            (403, "subscription_owned_by_another_account", "another Apple Account"),
            (403, "owner_required", "owner"),
        ]
        for (status, code, snippet) in cases {
            let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
            mock.billingStatusValue = .free
            mock.failOnce["billingSync"] = .server(status, #"{"error":{"code":"\#(code)","message":"\#(code)"}}"#)
            let manager = BillingManager(api: mock, backend: MockStoreKitBackend())
            let ok = await manager.purchase(tier: .pro, cadence: .monthly)
            XCTAssertFalse(ok)
            XCTAssertTrue(manager.error?.localizedCaseInsensitiveContains(snippet) == true, "expected '\(snippet)' in '\(manager.error ?? "nil")'")
        }
    }

    func testRestorePurchasesSyncsEntitlementOrExplainsNoneFound() async {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.billingStatusValue = .free
        let backend = MockStoreKitBackend()
        backend.restorableReceipt = nil
        let manager = BillingManager(api: mock, backend: backend)

        let none = await manager.restorePurchases()
        XCTAssertFalse(none)
        XCTAssertTrue(manager.error?.contains("No active Lull subscription") == true)

        backend.restorableReceipt = ("mock-tx-\(BillingProductID.proAnnual)", "mock-rn-\(BillingProductID.proAnnual)")
        let restored = await manager.restorePurchases()
        XCTAssertTrue(restored)
        XCTAssertEqual(manager.tier, .pro)
        XCTAssertEqual(mock.syncBillingCalls.last?.signedRenewalInfo, "mock-rn-\(BillingProductID.proAnnual)")
    }

    // MARK: Lapse cleanup & 402 handling

    func testTransitionToFreeClearsStalePlanAndFiresCallback() async throws {
        let (store, mock, _) = try makeStore()
        await store.refresh()
        XCTAssertNotNil(store.plan, "seeded active store starts with a plan")

        let manager = BillingManager(api: mock, backend: MockStoreKitBackend())
        store.isFreeMode = { manager.isFree }
        var becameFreeCount = 0
        manager.onBecameFree = {
            becameFreeCount += 1
            store.clearPlanForFreeMode()
        }

        mock.billingStatusValue = .sample(tier: .standard)
        await manager.refreshStatus()
        XCTAssertEqual(becameFreeCount, 0)
        XCTAssertNotNil(store.plan)

        mock.billingStatusValue = .free
        await manager.refreshStatus()
        XCTAssertEqual(becameFreeCount, 1)
        XCTAssertNil(store.plan, "stale AI plan rows are cleared when entitlement lapses")
        XCTAssertNil(store.statusLine)
        XCTAssertNil(store.decision)
        XCTAssertNil(store.question)
        XCTAssertFalse(store.planNotRefreshed)

        // Subsequent sync/refresh in free mode must never re-hydrate stale AI plan rows.
        await store.refresh()
        XCTAssertNil(store.plan, "sync in free mode must not re-hydrate stale plan rows")
        XCTAssertNil(store.statusLine)
    }

    func testPlanPickerHidesFreeTrialCopyWhenIntroOfferIneligible() {
        let ineligibleStd = BillingProductInfo(id: BillingProductID.standardAnnual, tier: .standard, cadence: .annual,
                                               price: Decimal(string: "119.99")!, displayPrice: "$119.99",
                                               hasIntroFreeTrial: false, introTrialDescription: nil)
        let ineligibleByok = BillingProductInfo(id: BillingProductID.byokAnnual, tier: .byok, cadence: .annual,
                                                price: Decimal(string: "19.99")!, displayPrice: "$19.99",
                                                hasIntroFreeTrial: false, introTrialDescription: nil)
        let eligibleStd = BillingProductInfo(id: BillingProductID.standardMonthly, tier: .standard, cadence: .monthly,
                                             price: Decimal(string: "12.99")!, displayPrice: "$12.99",
                                             hasIntroFreeTrial: true, introTrialDescription: "7-day free trial")

        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: eligibleStd), "Try Standard free for 7 days")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: ineligibleStd), "Subscribe to Standard")
        XCTAssertEqual(PlanPickerContent.standardSubline(for: ineligibleStd), "Cancel anytime")
        let byokText = PlanPickerContent.byokLinkText(price: "$19.99", cadence: .annual, savingsPercent: 16, product: ineligibleByok)
        XCTAssertFalse(byokText.localizedCaseInsensitiveContains("trial"), "ineligible BYOK must not advertise a free trial")
        XCTAssertTrue(byokText.contains("Save 16%"))
    }

    func testStoreChatAndReplanHandle402SubscriptionRequired() async throws {
        let (store, mock, _) = try makeStore()
        mock.billingStatusValue = .free
        var subRequiredCalls = 0
        store.onSubscriptionRequired = { subRequiredCalls += 1 }

        await store.send("When is the next nap?")
        XCTAssertEqual(subRequiredCalls, 1)
        XCTAssertTrue(store.chat.last?.text.contains("paused") == true)
        XCTAssertFalse(store.chat.last?.text.contains("reach the server") == true)

        mock.markPlanShifted()
        await store.retryPlan()
        XCTAssertEqual(subRequiredCalls, 2)
    }

    // MARK: Family exit & duplicate subscription warnings

    func testFamilyExitAndJoinDuplicateSubscriptionWarnings() async {
        let mock = MockAPIClient(clock: { self.clockNow }, seed: false)
        mock.simulateJoin(name: "Sam")
        let family = FamilyModel(api: mock, defaults: UserDefaults(suiteName: "lull.billing.test.\(UUID().uuidString)")!, clock: { self.clockNow })
        family.isPayer = { true }
        await family.load()

        XCTAssertTrue(family.deleteConfirmation.contains("won't cancel your Apple subscription"))
        XCTAssertTrue(family.leaveConfirmation.contains("won't cancel your Apple subscription"))

        // Payer removal warning works by payerMemberId even when the payer has no displayName.
        family.isPayer = { false }
        family.hasSubscriptionPayer = { true }
        let namelessPayer = MemberDTO(id: "m-payer", displayName: nil, role: .owner)
        let otherCaregiver = MemberDTO(id: "m-other", displayName: "Alex", role: .caregiver)
        family.payerMemberId = { "m-payer" }
        XCTAssertTrue(family.removeConfirmation(for: namelessPayer).contains("detaches their subscription"))
        XCTAssertFalse(family.removeConfirmation(for: otherCaregiver).contains("detaches their subscription"))

        mock.prepareInvite(token: "tok-dup", inviter: "Jordan", babies: ["Theo"])
        mock.hasFamilyData = false
        mock.duplicateSubscriptionOnAccept = true
        let join = JoinModel(api: mock, signedIn: { true })
        await join.load(token: "tok-dup")
        await join.accept()
        XCTAssertTrue(join.duplicateSubscriptionWarning)
    }
}
