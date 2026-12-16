import XCTest
@testable import Lull

@MainActor final class SettingsComplianceTests: XCTestCase {

    // MARK: iPhone & iPad Settings visibility by tier

    func testSettingsPartsHideModelKeyOnManagedTiersAndShowOnBYOK() {
        let standard = BillingStatusDTO.sample(tier: .standard)
        let pro = BillingStatusDTO.sample(tier: .pro)
        let byok = BillingStatusDTO.sample(tier: .byok)
        let free = BillingStatusDTO.free

        XCTAssertTrue(SettingsPart.visibleCases(for: standard).contains(.subscription))
        XCTAssertFalse(SettingsPart.visibleCases(for: standard).contains(.modelKey), "Standard hides Model & key in iPad sidebar")
        XCTAssertFalse(SettingsPart.visibleCases(for: pro).contains(.modelKey), "Pro hides Model & key in iPad sidebar")
        XCTAssertTrue(SettingsPart.visibleCases(for: byok).contains(.modelKey), "BYOK shows Model & key in iPad sidebar")
        XCTAssertFalse(SettingsPart.visibleCases(for: free).contains(.modelKey), "Free hides Model & key")
        XCTAssertFalse(SettingsPart.visibleCases(for: nil).contains(.modelKey), "Unknown/offline billing hides Model & key")
        XCTAssertFalse(SettingsPart.visibleListBlocks(for: nil).contains(.modelKey), "Unknown/offline billing hides Model & key on iPhone")

        XCTAssertFalse(SettingsPart.visibleListBlocks(for: standard).contains(.modelKey), "Standard hides Model & key on iPhone")
        XCTAssertTrue(SettingsPart.visibleListBlocks(for: standard).contains(.subscription))
        XCTAssertTrue(SettingsPart.visibleListBlocks(for: standard).contains(.about))
        XCTAssertTrue(SettingsPart.visibleListBlocks(for: byok).contains(.modelKey), "BYOK shows Model & key on iPhone")

        XCTAssertEqual(SettingsPart.fallbackSelection(current: .modelKey, billing: standard), .subscription,
                       "switching from BYOK to Standard does not strand the iPad split on hidden Model & key")
        XCTAssertEqual(SettingsPart.fallbackSelection(current: .notifications, billing: standard), .notifications)
    }

    // MARK: Subscription presentation logic

    func testSubscriptionDisplayCoversPayerNonPayerCompSteppedDownAndDowngrade() {
        let payer = BillingStatusDTO.sample(tier: .standard, cadence: .annual, status: .active, isPayer: true, payerName: "Clement")
        let payerView = SubscriptionPresentation(status: payer, isOwner: true, ownerName: nil)
        XCTAssertEqual(payerView.planTitle, "Lull Standard")
        XCTAssertEqual(payerView.detailLine, "Annual")
        XCTAssertTrue(payerView.showsManageSubscriptions)
        XCTAssertNil(payerView.paidByLabel)
        XCTAssertNil(payerView.steppedDownNote)

        let nonPayer = BillingStatusDTO.sample(tier: .pro, cadence: .monthly, status: .gracePeriod, isPayer: false, payerName: "Jordan", showBillingGraceBanner: false)
        let nonPayerView = SubscriptionPresentation(status: nonPayer, isOwner: false, ownerName: "Jordan")
        XCTAssertEqual(nonPayerView.planTitle, "Lull Pro")
        XCTAssertEqual(nonPayerView.detailLine, "Monthly", "caregivers never see payment failure detail during billing grace")
        XCTAssertFalse(nonPayerView.showsManageSubscriptions)
        XCTAssertEqual(nonPayerView.paidByLabel, "Paid by Jordan")

        let payerGrace = BillingStatusDTO.sample(tier: .standard, cadence: .monthly, status: .gracePeriod, isPayer: true, payerName: "Clement", showBillingGraceBanner: true)
        XCTAssertEqual(SubscriptionPresentation(status: payerGrace, isOwner: true, ownerName: nil).detailLine, "Monthly · Payment issue")

        let comp = BillingStatusDTO.sample(tier: .pro, isComplimentary: true, overrideReason: "founder")
        let compView = SubscriptionPresentation(status: comp, isOwner: true, ownerName: nil)
        XCTAssertEqual(compView.planTitle, "Lull Pro")
        XCTAssertEqual(compView.badge, "Complimentary")
        XCTAssertFalse(compView.showsManageSubscriptions)
        XCTAssertTrue(compView.showsFounderDebug)

        var stepped = BillingStatusDTO.sample(tier: .standard, cadence: .monthly, steppedDown: true)
        stepped.pendingByokKeyNeeded = true
        let steppedView = SubscriptionPresentation(status: stepped, isOwner: true, ownerName: nil)
        XCTAssertEqual(steppedView.steppedDownNote, "High usage this month — using our faster model until your allowance refreshes.")
        XCTAssertFalse(steppedView.steppedDownNote?.contains("$") == true, "no raw dollar spend shown on managed tiers")
        XCTAssertTrue(steppedView.showsPendingByokKeyPrompt)

        var byokNoKey = BillingStatusDTO.sample(tier: .byok, cadence: .monthly)
        byokNoKey.byokKeyNeeded = true
        let byokView = SubscriptionPresentation(status: byokNoKey, isOwner: true, ownerName: nil)
        XCTAssertTrue(byokView.showsByokKeyNeededPrompt)

        let freeView = SubscriptionPresentation(status: .free, isOwner: true, ownerName: nil)
        XCTAssertEqual(freeView.planTitle, "Free")
        XCTAssertEqual(freeView.detailLine, "Manual logging")
        XCTAssertTrue(freeView.showsSubscribeButton)
    }

    // MARK: Guideline 3.1.1

    func testConnectNoteOmitsExternalOpenRouterURL() {
        XCTAssertTrue(SettingsModel.connectNote.contains("old key"))
        XCTAssertFalse(SettingsModel.connectNote.localizedCaseInsensitiveContains("openrouter.ai"))
        XCTAssertFalse(SettingsModel.connectNote.localizedCaseInsensitiveContains("http"))
    }

    // MARK: Privacy manifest

    func testPrivacyManifestDeclaresCollectedDataTypes() throws {
        let bundle = Bundle(for: AppStore.self)
        let url = try XCTUnwrap(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"),
                                "PrivacyInfo.xcprivacy must be bundled in Lull.app")
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        let collected = try XCTUnwrap(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let appFunctionality = (linked: true, purposes: ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])
        let expected: [String: (linked: Bool, purposes: [String])] = [
            "NSPrivacyCollectedDataTypeName": appFunctionality,
            "NSPrivacyCollectedDataTypeUserID": appFunctionality,
            "NSPrivacyCollectedDataTypePurchaseHistory": appFunctionality,
            "NSPrivacyCollectedDataTypeOtherUserContent": appFunctionality,
            "NSPrivacyCollectedDataTypeDeviceID": appFunctionality,
            "NSPrivacyCollectedDataTypeProductInteraction": (linked: false, purposes: ["NSPrivacyCollectedDataTypePurposeAnalytics"]),
        ]
        let declaredTypes = collected.compactMap { $0["NSPrivacyCollectedDataType"] as? String }
        XCTAssertEqual(collected.count, expected.count)
        XCTAssertEqual(Set(declaredTypes), Set(expected.keys))
        for entry in collected {
            let type = try XCTUnwrap(entry["NSPrivacyCollectedDataType"] as? String)
            let rule = try XCTUnwrap(expected[type], type)
            XCTAssertEqual(entry["NSPrivacyCollectedDataTypeLinked"] as? Bool, rule.linked, type)
            XCTAssertEqual(entry["NSPrivacyCollectedDataTypeTracking"] as? Bool, false, type)
            XCTAssertEqual(entry["NSPrivacyCollectedDataTypePurposes"] as? [String], rule.purposes, type)
        }
    }

    func testPrivacyManifestDeclaresUnlinkedProductInteractionForAnalytics() throws {
        let bundle = Bundle(for: AppStore.self)
        let url = try XCTUnwrap(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let collected = try XCTUnwrap(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let entries = collected.filter { $0["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataTypeProductInteraction" }
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry["NSPrivacyCollectedDataTypeLinked"] as? Bool, false)
        XCTAssertEqual(entry["NSPrivacyCollectedDataTypeTracking"] as? Bool, false)
        XCTAssertEqual(entry["NSPrivacyCollectedDataTypePurposes"] as? [String], ["NSPrivacyCollectedDataTypePurposeAnalytics"])
    }
}
