import XCTest
@testable import Lull

/// LUL-7: optional OpenRouter BYOK on Standard & Pro (owner opt-in, `preferByok`).
@MainActor final class OptionalByokTests: XCTestCase {
    private var containers: [Any] = []

    private func status(_ tier: BillingTier, preferByok: Bool = false, byokKeyNeeded: Bool = false, steppedDown: Bool = false) -> BillingStatusDTO {
        var s = BillingStatusDTO.sample(tier: tier, steppedDown: steppedDown)
        s.preferByok = preferByok
        s.byokKeyNeeded = byokKeyNeeded
        return s
    }

    // MARK: SettingsPart

    func testModelKeyShowsOnlyForPureByokOrManagedWithPreferByok() {
        XCTAssertFalse(SettingsPart.showsModelKey(for: status(.standard)))
        XCTAssertFalse(SettingsPart.showsModelKey(for: status(.pro)))
        XCTAssertTrue(SettingsPart.showsModelKey(for: status(.standard, preferByok: true)))
        XCTAssertTrue(SettingsPart.showsModelKey(for: status(.pro, preferByok: true)))
        XCTAssertTrue(SettingsPart.showsModelKey(for: status(.byok)))
        XCTAssertFalse(SettingsPart.showsModelKey(for: .free))
        XCTAssertFalse(SettingsPart.showsModelKey(for: nil))
        // A stray flag on Free never reveals Model & key.
        var free = BillingStatusDTO.free
        free.preferByok = true
        XCTAssertFalse(SettingsPart.showsModelKey(for: free))
        XCTAssertTrue(SettingsPart.visibleListBlocks(for: status(.pro, preferByok: true)).contains(.modelKey))
    }

    func testFallbackSelectionLeavesModelKeyWhenPreferByokTurnsOff() {
        XCTAssertEqual(SettingsPart.fallbackSelection(current: .modelKey, billing: status(.standard, preferByok: true)), .modelKey)
        XCTAssertEqual(SettingsPart.fallbackSelection(current: .modelKey, billing: status(.standard, preferByok: false)), .subscription)
    }

    // MARK: SubscriptionPresentation

    func testOptInToggleIsOwnerOnlyOnManagedTiers() {
        XCTAssertTrue(SubscriptionPresentation(status: status(.standard), isOwner: true, ownerName: nil).showsPreferByokToggle)
        XCTAssertTrue(SubscriptionPresentation(status: status(.pro), isOwner: true, ownerName: nil).showsPreferByokToggle)
        var comp = BillingStatusDTO.sample(tier: .pro, isComplimentary: true, overrideReason: "beta_tester")
        comp.preferByok = false
        XCTAssertTrue(SubscriptionPresentation(status: comp, isOwner: true, ownerName: nil).showsPreferByokToggle,
                      "complimentary Standard/Pro owners can opt in too")
        XCTAssertFalse(SubscriptionPresentation(status: status(.standard), isOwner: false, ownerName: "Jordan").showsPreferByokToggle)
        XCTAssertFalse(SubscriptionPresentation(status: .free, isOwner: true, ownerName: nil).showsPreferByokToggle)
        XCTAssertFalse(SubscriptionPresentation(status: status(.byok), isOwner: true, ownerName: nil).showsPreferByokToggle)
        XCTAssertFalse(SubscriptionPresentation(status: nil, isOwner: true, ownerName: nil).showsPreferByokToggle)

        let on = SubscriptionPresentation(status: status(.standard, preferByok: true), isOwner: true, ownerName: nil)
        XCTAssertTrue(on.preferByokOn)
        XCTAssertFalse(SubscriptionPresentation(status: status(.standard), isOwner: true, ownerName: nil).preferByokOn)
    }

    func testOptInCopyIsNeutralAndHasTheConsentCaption() {
        XCTAssertEqual(BillingCopy.preferByokToggle, "Use my own OpenRouter key")
        XCTAssertEqual(BillingCopy.preferByokConsent,
                       "When enabled, AI calls use your OpenRouter account and follow your OpenRouter privacy settings instead of Lull's managed zero-data-retention routing.")
        XCTAssertEqual(BillingCopy.switchBackToIncludedAI, "Switch back to Lull's included AI")
        XCTAssertEqual(BillingCopy.switchBackConfirmation,
                       "Switch back to Lull's included AI? Your saved OpenRouter key will be permanently deleted from Lull's server.")
        for text in [BillingCopy.preferByokConsent, BillingCopy.switchBackConfirmation, BillingCopy.optionalByokKeyNeeded] {
            XCTAssertFalse(text.lowercased().contains("buy"))
            XCTAssertFalse(text.lowercased().contains("http"))
        }
    }

    func testSteppedDownNoteHiddenWhileUsingOwnKey() {
        XCTAssertNotNil(SubscriptionPresentation(status: status(.standard, steppedDown: true), isOwner: true, ownerName: nil).steppedDownNote)
        XCTAssertNil(SubscriptionPresentation(status: status(.standard, preferByok: true, steppedDown: true), isOwner: true, ownerName: nil).steppedDownNote)
    }

    func testKeyNeededOnManagedOffersOneTapSwitchBackForOwnersAndANoteForCaregivers() {
        let owner = SubscriptionPresentation(status: status(.standard, preferByok: true, byokKeyNeeded: true), isOwner: true, ownerName: nil)
        XCTAssertTrue(owner.showsByokKeyNeededPrompt)
        XCTAssertTrue(owner.showsSwitchBackToIncludedAI)
        XCTAssertEqual(owner.byokKeyNeededText, BillingCopy.optionalByokKeyNeeded)

        let caregiver = SubscriptionPresentation(status: status(.pro, preferByok: true, byokKeyNeeded: true), isOwner: false, ownerName: "Jordan")
        XCTAssertFalse(caregiver.showsByokKeyNeededPrompt)
        XCTAssertFalse(caregiver.showsSwitchBackToIncludedAI)
        XCTAssertEqual(caregiver.ownerNote, "Ask Jordan to check the OpenRouter key or switch back to Lull's included AI.")

        // Pure BYOK has no included AI to switch back to.
        let byok = SubscriptionPresentation(status: status(.byok, byokKeyNeeded: true), isOwner: true, ownerName: nil)
        XCTAssertTrue(byok.showsByokKeyNeededPrompt)
        XCTAssertFalse(byok.showsSwitchBackToIncludedAI)
        XCTAssertNotEqual(byok.byokKeyNeededText, BillingCopy.optionalByokKeyNeeded)
    }

    // MARK: BillingStatusDTO decoding

    func testBillingStatusDecodesLegacyPayloadWithoutPreferByokAsFalse() throws {
        let legacy = """
        {"tier":"standard","source":"subscription","status":"active","cadence":"monthly",
         "productId":"baby.lull.sub.standard.monthly","autoRenewProductId":"baby.lull.sub.standard.monthly",
         "currentPeriodEnd":"2027-01-15T14:00:00.000Z","graceExpiresAt":null,"transitionGraceUntil":null,
         "isPayer":true,"payerName":"Clement","isComplimentary":false,"overrideReason":null,
         "showBillingGraceBanner":false,"showTransitionGraceBanner":false,"pendingByokKeyNeeded":false,
         "byokKeyNeeded":false,"appAccountToken":null,"steppedDown":false,"environment":"production"}
        """
        let s = try LullJSON.decoder.decode(BillingStatusDTO.self, from: Data(legacy.utf8))
        XCTAssertFalse(s.preferByok)
        XCTAssertEqual(s.tier, .standard)

        let withFlag = legacy.replacingOccurrences(of: #""environment":"production"}"#, with: #""environment":"production","preferByok":true}"#)
        let on = try LullJSON.decoder.decode(BillingStatusDTO.self, from: Data(withFlag.utf8))
        XCTAssertTrue(on.preferByok)
        XCTAssertEqual(on.payerName, "Clement")
        XCTAssertEqual(on.currentPeriodEnd, s.currentPeriodEnd)

        // Round-trips (encode then decode) keep the flag.
        let again = try LullJSON.decoder.decode(BillingStatusDTO.self, from: try LullJSON.encoder.encode(on))
        XCTAssertTrue(again.preferByok)
    }

    func testSettingsDecodesPreferByok() throws {
        let json = #"{"model":null,"reasoning":null,"todayCostUsd":null,"shortlist":[],"hasOpenRouterKey":false,"preferByok":false}"#
        XCTAssertEqual(try LullJSON.decoder.decode(SettingsDTO.self, from: Data(json.utf8)).preferByok, false)
        let legacy = #"{"model":null,"reasoning":null,"todayCostUsd":null,"shortlist":[]}"#
        XCTAssertNil(try LullJSON.decoder.decode(SettingsDTO.self, from: Data(legacy.utf8)).preferByok)
    }

    // MARK: SettingsModel against the mock server

    private func model(tier: BillingTier = .standard, key: Bool = false) throws -> (SettingsModel, MockAPIClient) {
        let mock = MockAPIClient(clock: { Date() }, seed: false)
        mock.billingStatusValue = .sample(tier: tier)
        if !key { mock.clearKeyForTests() }
        let c = try LullSchema.container(inMemory: true)
        containers.append(c)
        let store = AppStore(api: mock, context: c.mainContext, session: SessionStore(useKeychain: false))
        return (SettingsModel(api: mock, store: store), mock)
    }

    func testTurningOnAsksTheServerAndRevealsKeyNeeded() async throws {
        let (s, mock) = try model()
        let ok = await s.setPreferByok(true)
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.lastPreferByok, true)
        XCTAssertEqual(s.settings?.preferByok, true)
        let billing = try await mock.billingStatus()
        XCTAssertTrue(billing.preferByok)
        XCTAssertTrue(billing.byokKeyNeeded)
        XCTAssertTrue(SettingsPart.showsModelKey(for: billing))
    }

    func testSwitchingBackDeletesTheKeyAndHidesModelKey() async throws {
        let (s, mock) = try model()
        _ = await s.setPreferByok(true)
        await s.setKey("sk-or-v1-test-0000000000000000000000000000abcd")
        XCTAssertEqual(s.settings?.hasOpenRouterKey, true)

        let ok = await s.switchBackToIncludedAI()
        XCTAssertTrue(ok)
        XCTAssertEqual(mock.deleteKeyCalls, 1)
        XCTAssertEqual(s.settings?.preferByok, false)
        XCTAssertEqual(s.settings?.hasOpenRouterKey, false)
        let billing = try await mock.billingStatus()
        XCTAssertFalse(billing.preferByok)
        XCTAssertFalse(billing.byokKeyNeeded)
        XCTAssertFalse(SettingsPart.showsModelKey(for: billing))
        XCTAssertEqual(SettingsPart.fallbackSelection(current: .modelKey, billing: billing), .subscription)
    }

    func testCaregiverCannotToggleOrSwitchBack() async throws {
        let (s, mock) = try model()
        mock.becomeCaregiver()
        let on = await s.setPreferByok(true)
        XCTAssertFalse(on)
        XCTAssertNotNil(s.byokError)
        let off = await s.switchBackToIncludedAI()
        XCTAssertFalse(off)
        XCTAssertEqual(mock.deleteKeyCalls, 0)
        let billing = try await mock.billingStatus()
        XCTAssertFalse(billing.preferByok)
    }
}
