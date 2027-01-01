import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-192: Onboarding Paywall Polish + Hide BYOK Outside Settings.
///
/// Commit 1 (RED) regression suite — compiles cleanly on `origin/main` (Release & DEBUG, zero Commit 2-only symbols)
/// and fails RED until Commit 2 implements the LUL-192 paywall polish and BYOK visibility rule.
@MainActor final class Lul192OnboardingPaywallTests: XCTestCase {
    private var harness: LayoutHarness?
    private var priorTint: StateTint = .asleep

    override func setUp() async throws {
        priorTint = TintState.shared.current
        TintState.shared.set(.asleep, animated: false)
    }

    override func tearDown() async throws {
        await closeHarness()
        TintState.shared.set(priorTint, animated: false)
    }

    private func closeHarness() async {
        if let h = harness { await h.close() }
        harness = nil
    }

    private static func planPickerSource() throws -> String {
        let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let url = testsDir.deletingLastPathComponent().appendingPathComponent("Lull/Billing/PlanPickerView.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 1. Main CTA wording (dynamic duration, never "Start 7-day free trial")

    func testPrimaryTitleUsesTryStandardFreeForDynamicDuration() {
        let eligibleAnnual = BillingProductInfo(
            id: BillingProductID.standardAnnual,
            tier: .standard,
            cadence: .annual,
            price: Decimal(string: "119.99")!,
            displayPrice: "$119.99",
            hasIntroFreeTrial: true,
            introTrialDescription: "7-day free trial"
        )
        let eligibleMonthly = BillingProductInfo(
            id: BillingProductID.standardMonthly,
            tier: .standard,
            cadence: .monthly,
            price: Decimal(string: "12.99")!,
            displayPrice: "$12.99",
            hasIntroFreeTrial: true,
            introTrialDescription: "7-day free trial"
        )
        let eligible14Day = BillingProductInfo(
            id: BillingProductID.standardAnnual,
            tier: .standard,
            cadence: .annual,
            price: Decimal(string: "119.99")!,
            displayPrice: "$119.99",
            hasIntroFreeTrial: true,
            introTrialDescription: "14-day free trial"
        )
        let ineligibleStandard = BillingProductInfo(
            id: BillingProductID.standardAnnual,
            tier: .standard,
            cadence: .annual,
            price: Decimal(string: "119.99")!,
            displayPrice: "$119.99",
            hasIntroFreeTrial: false,
            introTrialDescription: nil
        )
        let proAnnual = BillingProductInfo(
            id: BillingProductID.proAnnual,
            tier: .pro,
            cadence: .annual,
            price: Decimal(string: "239.99")!,
            displayPrice: "$239.99",
            hasIntroFreeTrial: false,
            introTrialDescription: nil
        )

        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: eligibleAnnual), "Try Standard free for 7 days")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: eligibleMonthly), "Try Standard free for 7 days")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: eligible14Day), "Try Standard free for 14 days")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: ineligibleStandard), "Subscribe to Standard")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .pro, product: proAnnual), "Subscribe to Pro")
        XCTAssertEqual(PlanPickerContent.standardSubline(for: ineligibleStandard), "Cancel anytime")
    }

    // MARK: - 2. Subtitle & fine-print disclosure copy

    func testOpaqueModelsNoteContainsOnlyModelsDisclosureForFinePrint() {
        XCTAssertEqual(
            BillingCopy.opaqueModelsNote,
            "Lull selects and continuously upgrades the underlying AI models.",
            "opaqueModelsNote moves to the fine print without repeating the caregivers line"
        )
    }

    // MARK: - 3. PlanPickerView source invariants (Pro subline, billing line, BYOK gating, zero AnyView)

    func testPlanPickerViewImplementsBenefitSubtitleCancelAnytimeBillingLineAndSettingsOnlyBYOK() throws {
        let src = try Self.planPickerSource()
        XCTAssertFalse(src.contains("AnyView"), "PlanPickerView must never use AnyView")
        XCTAssertFalse(src.contains("\"Upgrade anytime\""), "Pro card subline must change from 'Upgrade anytime' to 'Cancel anytime'")
        XCTAssertFalse(
            src.contains("subtitle: BillingCopy.opaqueModelsNote"),
            "PlanPickerContent subtitle must be benefit-first, not BillingCopy.opaqueModelsNote"
        )
        XCTAssertTrue(
            src.contains("accessibilityIdentifier(\"planPicker.billingLine\")"),
            "PlanPickerContent must render the Apple Guideline 3.1.2 billing line with accessibilityIdentifier planPicker.billingLine"
        )
        XCTAssertTrue(
            src.contains("showsBYOK(source:"),
            "PlanPickerContent must gate BYOK visibility via showsBYOK(source:) == (source == .settings)"
        )
    }

    // MARK: - 4. PlanPickerContent renders cleanly in LayoutHarness

    func testPlanPickerContentRendersWithoutCrashInLayoutHarness() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let fixedNow = try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 12, minute: 0)))
        let mock = MockAPIClient(clock: { fixedNow }, seed: false)
        mock.billingStatusValue = .free
        let billing = BillingManager(api: mock, backend: MockStoreKitBackend())
        await billing.loadProducts()

        let view = ScrollView {
            PlanPickerContent(
                billing: billing,
                isOnboarding: true,
                source: .onboarding,
                onSelectManaged: { _, _ in },
                onSelectBYOK: { _ in },
                onRestore: {},
                onContinueFree: {}
            )
            .padding(.horizontal, 24)
            .padding(.bottom, 30)
        }
        .background(Backdrop())
        .preferredColorScheme(.dark)

        let h = try LayoutHarness(view, device: .iPhone17Pro, typeSize: .large)
        harness = h
        h.window.overrideUserInterfaceStyle = .dark
        _ = await h.settle([], quiet: 0.3, timeout: 4)
        XCTAssertNotNil(h.rootView)
        await closeHarness()
    }
}
