import SwiftUI
import UIKit
import XCTest
@testable import Lull

/// LUL-192: Onboarding Paywall Polish + Hide BYOK Outside Settings.
///
/// Covers:
/// - Pure-function copy & visibility rules (`primaryTitle`, `billingLine`, `formatCancelByDate`,
///   `subtitleText`, `finePrintModelsText`, `proSubline`, `standardSubline`, `showsBYOK(source:)`, `BillingTrialPeriod`).
/// - `#if DEBUG` `LULL_PAYWALL_INELIGIBLE=1` hook (`UITestSwitches.paywallIntroIneligible` + `MockStoreKitBackend.catalog(introOfferEligible:)`).
/// - LUL-189 body-depth & zero-`AnyView` invariants on `PlanPickerContent` / `PlanPickerSheet`.
/// - Real `LayoutHarness` AX5 geometry verification (billing line sits below CTA, wraps cleanly unclipped).
/// - Deterministic 11-shot P&D Screenshot Matrix gated on `LULL_LUL192_SHOTS`.
@MainActor final class Lul192OnboardingPaywallTests: XCTestCase {
    private var harness: LayoutHarness?
    private var priorTint: StateTint = .asleep

    private static var utcCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private static let enUS = Locale(identifier: "en_US")
    private static let enGB = Locale(identifier: "en_GB")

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

    private static func utcDate(year: Int, month: Int, day: Int, hour: Int = 12) throws -> Date {
        try XCTUnwrap(utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }

    private static func planPickerSource() throws -> String {
        let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let url = testsDir.deletingLastPathComponent().appendingPathComponent("Lull/Billing/PlanPickerView.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func makeProduct(
        tier: BillingTier,
        cadence: BillingCadence,
        price: String,
        displayPrice: String,
        eligible: Bool,
        period: BillingTrialPeriod? = nil,
        description: String? = nil
    ) -> BillingProductInfo {
        let id = BillingProductID.productID(tier: tier, cadence: cadence) ?? "baby.lull.sub.test"
        let resolvedPeriod = eligible ? period : nil
        let resolvedDesc = eligible ? (description ?? resolvedPeriod?.cardDescription) : nil
        return BillingProductInfo(
            id: id,
            tier: tier,
            cadence: cadence,
            price: Decimal(string: price)!,
            displayPrice: displayPrice,
            hasIntroFreeTrial: eligible,
            introTrialDescription: resolvedDesc,
            introTrialPeriod: resolvedPeriod
        )
    }

    // MARK: - 1. Main CTA wording ({Standard, Pro} x {annual, monthly} x {eligible, not eligible} + dynamic periods)

    func testPrimaryTitleUsesTryStandardFreeForDynamicDuration() {
        let sevenDayWeek = BillingTrialPeriod(unit: .week, value: 1)
        let fourteenDays = BillingTrialPeriod(unit: .day, value: 14)
        let oneMonth = BillingTrialPeriod(unit: .month, value: 1)
        let oneDay = BillingTrialPeriod(unit: .day, value: 1)

        // Eligible Standard (annual + monthly) with StoreKit P1W -> "7 days"
        let stdAnnualEligible = Self.makeProduct(tier: .standard, cadence: .annual, price: "119.99", displayPrice: "$119.99", eligible: true, period: sevenDayWeek)
        let stdMonthlyEligible = Self.makeProduct(tier: .standard, cadence: .monthly, price: "12.99", displayPrice: "$12.99", eligible: true, period: sevenDayWeek)
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: stdAnnualEligible), "Try Standard free for 7 days")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: stdMonthlyEligible), "Try Standard free for 7 days")

        // Custom trial durations prove nothing is hard-coded to "7"
        let std14Day = Self.makeProduct(tier: .standard, cadence: .annual, price: "119.99", displayPrice: "$119.99", eligible: true, period: fourteenDays)
        let std1Month = Self.makeProduct(tier: .standard, cadence: .monthly, price: "12.99", displayPrice: "$12.99", eligible: true, period: oneMonth)
        let std1Day = Self.makeProduct(tier: .standard, cadence: .monthly, price: "12.99", displayPrice: "$12.99", eligible: true, period: oneDay)
        let stdDescOnly14Day = BillingProductInfo(
            id: BillingProductID.standardAnnual,
            tier: .standard,
            cadence: .annual,
            price: Decimal(string: "119.99")!,
            displayPrice: "$119.99",
            hasIntroFreeTrial: true,
            introTrialDescription: "14-day free trial"
        )
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: std14Day), "Try Standard free for 14 days")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: std1Month), "Try Standard free for 1 month")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: std1Day), "Try Standard free for 1 day")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: stdDescOnly14Day), "Try Standard free for 14 days")

        // Not eligible Standard (annual + monthly + nil product + degenerate unknown StoreKit period)
        let stdAnnualIneligible = Self.makeProduct(tier: .standard, cadence: .annual, price: "119.99", displayPrice: "$119.99", eligible: false)
        let stdMonthlyIneligible = Self.makeProduct(tier: .standard, cadence: .monthly, price: "12.99", displayPrice: "$12.99", eligible: false)
        let stdUnknownPeriod = BillingProductInfo(
            id: BillingProductID.standardAnnual,
            tier: .standard,
            cadence: .annual,
            price: Decimal(string: "119.99")!,
            displayPrice: "$119.99",
            hasIntroFreeTrial: true,
            introTrialDescription: nil,
            introTrialPeriod: nil
        )
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: stdAnnualIneligible), "Subscribe to Standard")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: stdMonthlyIneligible), "Subscribe to Standard")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: nil), "Subscribe to Standard")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .standard, product: stdUnknownPeriod), "Subscribe to Standard")
        XCTAssertNil(PlanPickerContent.billingLine(tier: .standard, cadence: .annual, product: stdUnknownPeriod))

        // Pro (annual + monthly, ineligible, nil, or even defensively flagged)
        let proAnnual = Self.makeProduct(tier: .pro, cadence: .annual, price: "239.99", displayPrice: "$239.99", eligible: false)
        let proMonthly = Self.makeProduct(tier: .pro, cadence: .monthly, price: "24.99", displayPrice: "$24.99", eligible: false)
        let proFlagged = Self.makeProduct(tier: .pro, cadence: .annual, price: "239.99", displayPrice: "$239.99", eligible: true, period: sevenDayWeek)
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .pro, product: proAnnual), "Subscribe to Pro")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .pro, product: proMonthly), "Subscribe to Pro")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .pro, product: nil), "Subscribe to Pro")
        XCTAssertEqual(PlanPickerContent.primaryTitle(tier: .pro, product: proFlagged), "Subscribe to Pro")

        // Standard card subline fallback
        XCTAssertEqual(PlanPickerContent.standardSubline(for: stdAnnualEligible), "7-day free trial")
        XCTAssertEqual(PlanPickerContent.standardSubline(for: stdAnnualIneligible), "Cancel anytime")
        XCTAssertEqual(PlanPickerContent.proSubline, "Cancel anytime")
    }

    // MARK: - 2. Apple Guideline 3.1.2 billing line

    func testBillingLineAnnualMonthlyLocalizedPricesDateRolloverAndNilCases() throws {
        let jan1 = try Self.utcDate(year: 2027, month: 1, day: 1)
        let sevenDay = BillingTrialPeriod(unit: .week, value: 1)

        // Annual + Monthly with USD on 2027-01-01 -> trial ends Jan 8, cancel-by = Jan 7
        let stdAnnual = Self.makeProduct(tier: .standard, cadence: .annual, price: "119.99", displayPrice: "$119.99", eligible: true, period: sevenDay)
        let stdMonthly = Self.makeProduct(tier: .standard, cadence: .monthly, price: "12.99", displayPrice: "$12.99", eligible: true, period: sevenDay)

        XCTAssertEqual(
            PlanPickerContent.billingLine(tier: .standard, cadence: .annual, product: stdAnnual, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS),
            "Free for 7 days, then $119.99/year. Cancel anytime in Settings before Jan 7 and you won't be charged."
        )
        XCTAssertEqual(
            PlanPickerContent.billingLine(tier: .standard, cadence: .monthly, product: stdMonthly, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS),
            "Free for 7 days, then $12.99/month. Cancel anytime in Settings before Jan 7 and you won't be charged."
        )

        // Localized StoreKit displayPrice pass-through (SGD, GBP) + en_GB date formatting
        let stdSGD = Self.makeProduct(tier: .standard, cadence: .annual, price: "169.98", displayPrice: "S$169.98", eligible: true, period: sevenDay)
        let stdGBP = Self.makeProduct(tier: .standard, cadence: .monthly, price: "11.99", displayPrice: "£11.99", eligible: true, period: sevenDay)
        XCTAssertEqual(
            PlanPickerContent.billingLine(tier: .standard, cadence: .annual, product: stdSGD, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS),
            "Free for 7 days, then S$169.98/year. Cancel anytime in Settings before Jan 7 and you won't be charged."
        )
        XCTAssertEqual(
            PlanPickerContent.billingLine(tier: .standard, cadence: .monthly, product: stdGBP, now: jan1, calendar: Self.utcCalendar, locale: Self.enGB),
            "Free for 7 days, then £11.99/month. Cancel anytime in Settings before 7 Jan and you won't be charged."
        )

        // Month rollover: Jan 28 + 7 days = Feb 4 -> cancel-by = Feb 3
        let jan28 = try Self.utcDate(year: 2027, month: 1, day: 28)
        XCTAssertEqual(
            PlanPickerContent.billingLine(tier: .standard, cadence: .annual, product: stdAnnual, now: jan28, calendar: Self.utcCalendar, locale: Self.enUS),
            "Free for 7 days, then $119.99/year. Cancel anytime in Settings before Feb 3 and you won't be charged."
        )

        // Year rollover: Dec 28, 2026 + 7 days = Jan 4, 2027 -> cancel-by = Jan 3
        let dec28 = try Self.utcDate(year: 2026, month: 12, day: 28)
        XCTAssertEqual(
            PlanPickerContent.billingLine(tier: .standard, cadence: .annual, product: stdAnnual, now: dec28, calendar: Self.utcCalendar, locale: Self.enUS),
            "Free for 7 days, then $119.99/year. Cancel anytime in Settings before Jan 3 and you won't be charged."
        )

        // Custom trial periods: 14 days (Jan 1 -> Jan 14), 1 month (Jan 1 -> Jan 31)
        let std14Day = Self.makeProduct(tier: .standard, cadence: .annual, price: "119.99", displayPrice: "$119.99", eligible: true, period: BillingTrialPeriod(unit: .day, value: 14))
        let std1Month = Self.makeProduct(tier: .standard, cadence: .monthly, price: "12.99", displayPrice: "$12.99", eligible: true, period: BillingTrialPeriod(unit: .month, value: 1))
        XCTAssertEqual(
            PlanPickerContent.billingLine(tier: .standard, cadence: .annual, product: std14Day, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS),
            "Free for 14 days, then $119.99/year. Cancel anytime in Settings before Jan 14 and you won't be charged."
        )
        XCTAssertEqual(
            PlanPickerContent.billingLine(tier: .standard, cadence: .monthly, product: std1Month, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS),
            "Free for 1 month, then $12.99/month. Cancel anytime in Settings before Jan 31 and you won't be charged."
        )

        // Nil when not eligible, Pro selected, or product not yet loaded
        let stdIneligible = Self.makeProduct(tier: .standard, cadence: .annual, price: "119.99", displayPrice: "$119.99", eligible: false)
        let proAnnual = Self.makeProduct(tier: .pro, cadence: .annual, price: "239.99", displayPrice: "$239.99", eligible: false)
        let proFlagged = Self.makeProduct(tier: .pro, cadence: .annual, price: "239.99", displayPrice: "$239.99", eligible: true, period: sevenDay)
        XCTAssertNil(PlanPickerContent.billingLine(tier: .standard, cadence: .annual, product: stdIneligible, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS))
        XCTAssertNil(PlanPickerContent.billingLine(tier: .standard, cadence: .monthly, product: nil, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS))
        XCTAssertNil(PlanPickerContent.billingLine(tier: .pro, cadence: .annual, product: proAnnual, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS))
        XCTAssertNil(PlanPickerContent.billingLine(tier: .pro, cadence: .annual, product: proFlagged, now: jan1, calendar: Self.utcCalendar, locale: Self.enUS))
    }

    // MARK: - 3. Subtitle & fine-print disclosure copy

    func testOpaqueModelsNoteContainsOnlyModelsDisclosureForFinePrint() {
        XCTAssertEqual(
            PlanPickerContent.subtitleText,
            "Lull plans naps and bedtime around your baby's real day and adjusts as you log. One plan covers up to 6 caregivers."
        )
        XCTAssertEqual(BillingCopy.paywallSubtitle, PlanPickerContent.subtitleText)
        XCTAssertFalse(
            PlanPickerContent.subtitleText.localizedCaseInsensitiveContains("AI models"),
            "Models sentence must NOT appear in the paywall subtitle"
        )
        XCTAssertEqual(
            BillingCopy.opaqueModelsNote,
            "Lull selects and continuously upgrades the underlying AI models.",
            "opaqueModelsNote moves to the fine print without repeating the caregivers line"
        )
        XCTAssertEqual(PlanPickerContent.finePrintModelsText, BillingCopy.opaqueModelsNote)
    }

    // MARK: - 4. BYOK visibility rule (`source == .settings` ONLY)

    func testShowsBYOKOnlyForSettingsSource() {
        XCTAssertFalse(PlanPickerContent.showsBYOK(source: .onboarding))
        XCTAssertFalse(PlanPickerContent.showsBYOK(source: .home))
        XCTAssertFalse(PlanPickerContent.showsBYOK(source: .chat))
        XCTAssertTrue(PlanPickerContent.showsBYOK(source: .settings))
    }

    // MARK: - 5. DEBUG-only LULL_PAYWALL_INELIGIBLE hook & MockStoreKitBackend catalog

    func testMockCatalogIneligibleStripsAllFreeTrials() {
        let eligible = MockStoreKitBackend.catalog(introOfferEligible: true)
        XCTAssertTrue(eligible.first { $0.tier == .standard && $0.cadence == .annual }?.hasIntroFreeTrial == true)
        XCTAssertNotNil(eligible.first { $0.tier == .standard && $0.cadence == .annual }?.introTrialPeriod)

        let ineligible = MockStoreKitBackend.catalog(introOfferEligible: false)
        XCTAssertEqual(ineligible.count, eligible.count)
        for item in ineligible {
            XCTAssertFalse(item.hasIntroFreeTrial, "\(item.id) must not advertise a free trial when ineligible")
            XCTAssertNil(item.introTrialDescription)
            XCTAssertNil(item.introTrialPeriod)
        }

        #if DEBUG
        XCTAssertTrue(UITestSwitches.paywallIntroIneligible(["LULL_PAYWALL_INELIGIBLE": "1"], isMock: true))
        XCTAssertFalse(UITestSwitches.paywallIntroIneligible(["LULL_PAYWALL_INELIGIBLE": "1"], isMock: false))
        XCTAssertFalse(UITestSwitches.paywallIntroIneligible([:], isMock: true))
        #endif
    }

    // MARK: - 6. Source & LUL-189 body-depth invariants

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

        let contentReflected = String(reflecting: PlanPickerContent.Body.self)
        let contentDepth = Lul189TabBodyTypeDepthTests.genericNestingDepth(contentReflected)
        XCTAssertLessThanOrEqual(contentDepth, Lul189TabBodyTypeDepthTests.maxSiblingTabBodyDepth, "PlanPickerContent.Body depth=\(contentDepth)")
        XCTAssertFalse(contentReflected.contains("AnyView"))

        let sheetReflected = String(reflecting: PlanPickerSheet.Body.self)
        let sheetDepth = Lul189TabBodyTypeDepthTests.genericNestingDepth(sheetReflected)
        XCTAssertLessThanOrEqual(sheetDepth, Lul189TabBodyTypeDepthTests.maxSiblingTabBodyDepth, "PlanPickerSheet.Body depth=\(sheetDepth)")
        XCTAssertFalse(sheetReflected.contains("AnyView"))
    }

    // MARK: - 7. LayoutHarness rendering & AX5 unclipped billing line geometry

    func testPlanPickerContentRendersWithoutCrashInLayoutHarness() async throws {
        let fixedNow = try Self.utcDate(year: 2027, month: 1, day: 1)
        let billing = await makeLoadedBilling(now: fixedNow, eligible: true)

        let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .annual, tier: .standard, scheme: .dark)
        let h = try LayoutHarness(view, device: .iPhone17Pro, typeSize: .large)
        harness = h
        h.window.overrideUserInterfaceStyle = .dark
        let settled = await h.settle(["planPicker.subscribe", "planPicker.billingLine"], quiet: 0.3, timeout: 5)
        XCTAssertTrue(settled, "Default onboarding paywall settled CTA & billing line probes: \(h.frames.keys.sorted())")
        let cta = h.frame("planPicker.subscribe")
        let line = h.frame("planPicker.billingLine")
        XCTAssertGreaterThanOrEqual(line.minY, cta.maxY - 1, "Billing line must sit strictly below the CTA button")
        XCTAssertLessThanOrEqual(line.maxX, LayoutHarness.Device.iPhone17Pro.size.width + 0.5, "Billing line must stay within screen width")
        await closeHarness()
    }

    func testOnboardingPaywallAX5BillingLineWrapsUnclippedBelowCTA() async throws {
        let fixedNow = try Self.utcDate(year: 2027, month: 1, day: 1)
        let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
        let device = LayoutHarness.Device.iPhone17Pro

        let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .annual, tier: .standard, scheme: .dark)
        let h = try LayoutHarness(view, device: device, typeSize: .accessibility5)
        harness = h
        h.window.overrideUserInterfaceStyle = .dark
        let settled = await h.settle(["planPicker.subscribe", "planPicker.billingLine"], quiet: 0.4, timeout: 6)
        XCTAssertTrue(settled, "AX5 onboarding paywall settled CTA & billing line probes: \(h.frames.keys.sorted())")
        guard settled else { await closeHarness(); return }

        let cta = h.frame("planPicker.subscribe")
        let line = h.frame("planPicker.billingLine")
        await closeHarness()

        XCTAssertGreaterThanOrEqual(line.minY, cta.maxY - 1, "AX5 billing line sits strictly below CTA: cta=\(cta), line=\(line)")
        XCTAssertLessThanOrEqual(line.maxX, device.size.width + 0.5, "AX5 billing line stays inside device width: \(line)")
        XCTAssertGreaterThanOrEqual(line.height, 140, "AX5 wrapped billing line must expand to full multi-line height (unclipped): \(line)")
    }

    // MARK: - 8. Deterministic Screenshot Matrix (LULL_LUL192_SHOTS)

    func testRenderLul192PaywallScreenshotMatrix() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dirPath = env["LULL_LUL192_SHOTS"], !dirPath.isEmpty else {
            throw XCTSkip("LULL_LUL192_SHOTS not set")
        }
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let savedTint = TintState.shared.current
        TintState.shared.set(.asleep, animated: false)
        defer { TintState.shared.set(savedTint, animated: false) }

        let fixedNow = try Self.utcDate(year: 2027, month: 1, day: 1)

        // 1a. Onboarding default Annual eligible — iPhone dark
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .annual, tier: .standard, scheme: .dark)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .dark, probes: ["planPicker.subscribe", "planPicker.billingLine"], filename: "1a-onboarding-default-annual-eligible-dark.png", to: dirURL)
        }

        // 1b. Onboarding default Annual eligible — iPhone light
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .annual, tier: .standard, scheme: .light)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .light, probes: ["planPicker.subscribe", "planPicker.billingLine"], filename: "1b-onboarding-default-annual-eligible-light.png", to: dirURL)
        }

        // 1c. Onboarding default Annual eligible — iPad Pro 13" dark
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .annual, tier: .standard, scheme: .dark)
            try await capture(view, device: .iPadPro13, typeSize: .large, style: .dark, probes: ["planPicker.subscribe", "planPicker.billingLine"], filename: "1c-onboarding-ipad-annual-eligible-dark.png", to: dirURL)
        }

        // 2. Onboarding default Monthly eligible — iPhone dark
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .monthly, tier: .standard, scheme: .dark)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .dark, probes: ["planPicker.subscribe", "planPicker.billingLine"], filename: "2-onboarding-default-monthly-eligible.png", to: dirURL)
        }

        // 3. Onboarding default Annual ineligible — iPhone dark
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: false)
            let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .annual, tier: .standard, scheme: .dark)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .dark, probes: ["planPicker.subscribe"], filename: "3-onboarding-default-annual-ineligible.png", to: dirURL)
        }

        // 4. Onboarding default Pro selected — iPhone dark
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .annual, tier: .pro, scheme: .dark)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .dark, probes: ["planPicker.subscribe"], filename: "4-onboarding-default-pro-selected.png", to: dirURL)
        }

        // 5. Onboarding AX5 Annual eligible — scrolled to frame CTA button + billing line cleanly unclipped
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let device = LayoutHarness.Device.iPhone17Pro
            let view = makeOnboardingView(billing: billing, now: fixedNow, cadence: .annual, tier: .standard, scheme: .dark)
            let h = try LayoutHarness(view, device: device, typeSize: .accessibility5)
            harness = h
            h.window.overrideUserInterfaceStyle = .dark
            _ = await h.settle(["planPicker.subscribe", "planPicker.billingLine"], quiet: 0.4, timeout: 6)
            if let sv = findScrollView(in: h), let ctaFrame = h.frames["planPicker.subscribe"] {
                let desiredTop = device.safeArea.top + 80
                let minY = -sv.adjustedContentInset.top
                let maxY = max(minY, sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.height)
                let targetY = min(maxY, max(minY, sv.contentOffset.y + (ctaFrame.minY - desiredTop)))
                sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: targetY), animated: false)
                h.window.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(250))
            }
            try writeSnapshot(h, filename: "5-onboarding-ax5-annual-eligible.png", to: dirURL)
            await closeHarness()
        }

        // 6. Settings → Subscription screen showing BYOK intact & unchanged
        do {
            let mock = MockAPIClient(clock: { fixedNow }, seed: true)
            mock.billingStatusValue = .sample(tier: .standard, cadence: .annual)
            let billing = BillingManager(api: mock, backend: MockStoreKitBackend())
            await billing.refreshStatus()
            await billing.loadProducts()
            let view = NavigationStack {
                Form {
                    SubscriptionSection(
                        billing: billing,
                        isOwner: true,
                        ownerName: "Clement",
                        onSubscribe: {},
                        onConnectKey: {}
                    )
                }
                .scrollContentBackground(.hidden)
                .background(Backdrop())
                .navigationTitle("Settings")
            }
            .preferredColorScheme(.dark)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .dark, probes: [], filename: "6-settings-subscription-byok-intact.png", to: dirURL)
        }

        // 7. Settings → Subscribe → PlanPickerSheet (source: .settings, BYOK link PRESENT)
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let view = PlanPickerSheet(
                billing: billing,
                isOwner: true,
                ownerName: "Clement",
                source: .settings,
                now: { fixedNow },
                calendar: Self.utcCalendar,
                locale: Self.enUS
            )
            .preferredColorScheme(.dark)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .dark, probes: ["planPicker.subscribe", "planPicker.billingLine"], filename: "7-settings-plan-picker-sheet-with-byok.png", to: dirURL)
        }

        // 8. Home → PlanPickerSheet (source: .home, NO BYOK link)
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let view = PlanPickerSheet(
                billing: billing,
                isOwner: true,
                ownerName: "Clement",
                source: .home,
                now: { fixedNow },
                calendar: Self.utcCalendar,
                locale: Self.enUS
            )
            .preferredColorScheme(.dark)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .dark, probes: ["planPicker.subscribe", "planPicker.billingLine"], filename: "8-home-plan-picker-sheet-no-byok.png", to: dirURL)
        }

        // 9. Chat → PlanPickerSheet (source: .chat, NO BYOK link)
        do {
            let billing = await makeLoadedBilling(now: fixedNow, eligible: true)
            let view = PlanPickerSheet(
                billing: billing,
                isOwner: true,
                ownerName: "Clement",
                source: .chat,
                now: { fixedNow },
                calendar: Self.utcCalendar,
                locale: Self.enUS
            )
            .preferredColorScheme(.dark)
            try await capture(view, device: .iPhone17Pro, typeSize: .large, style: .dark, probes: ["planPicker.subscribe", "planPicker.billingLine"], filename: "9-chat-plan-picker-sheet-no-byok.png", to: dirURL)
        }
    }

    // MARK: - Helpers

    private func makeLoadedBilling(now: Date, eligible: Bool) async -> BillingManager {
        let mock = MockAPIClient(clock: { now }, seed: false)
        mock.billingStatusValue = .free
        let backend = MockStoreKitBackend()
        backend.catalog = MockStoreKitBackend.catalog(introOfferEligible: eligible)
        let billing = BillingManager(api: mock, backend: backend)
        await billing.loadProducts()
        return billing
    }

    private func makeOnboardingView(
        billing: BillingManager,
        now: Date,
        cadence: BillingCadence,
        tier: BillingTier,
        scheme: ColorScheme
    ) -> some View {
        ZStack {
            Backdrop()
            ScrollView {
                PlanPickerContent(
                    billing: billing,
                    isOnboarding: true,
                    source: .onboarding,
                    initialCadence: cadence,
                    initialTier: tier,
                    now: { now },
                    calendar: Self.utcCalendar,
                    locale: Self.enUS,
                    onSelectManaged: { _, _ in },
                    onSelectBYOK: { _ in },
                    onRestore: {},
                    onContinueFree: {}
                )
                .padding(.horizontal, 24)
                .padding(.bottom, 30)
            }
        }
        .preferredColorScheme(scheme)
    }

    private func findScrollView(in harness: LayoutHarness) -> UIScrollView? {
        guard let root = harness.rootView else { return nil }
        var candidates: [UIScrollView] = []
        var stack: [UIView] = [root]
        while let v = stack.popLast() {
            if let sv = v as? UIScrollView, !sv.isHidden, sv.bounds.width > 100, sv.bounds.height > 100 {
                candidates.append(sv)
            }
            stack.append(contentsOf: v.subviews)
        }
        return candidates.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
    }

    private func capture<V: View>(
        _ view: V,
        device: LayoutHarness.Device,
        typeSize: DynamicTypeSize,
        style: UIUserInterfaceStyle,
        probes: [String],
        filename: String,
        to dirURL: URL
    ) async throws {
        let h = try LayoutHarness(view, device: device, typeSize: typeSize)
        harness = h
        h.window.overrideUserInterfaceStyle = style
        _ = await h.settle(probes, quiet: 0.4, timeout: 6)
        try? await Task.sleep(for: .milliseconds(200))
        h.window.layoutIfNeeded()
        try writeSnapshot(h, filename: filename, to: dirURL)
        await closeHarness()
    }

    private func writeSnapshot(_ harness: LayoutHarness, filename: String, to dirURL: URL) throws {
        let root = try XCTUnwrap(harness.rootView, "rendered rootView")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: harness.device.size, format: format).image { _ in
            _ = root.drawHierarchy(in: root.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData(), "PNG encoding for \(filename)")
        XCTAssertGreaterThan(png.count, 1_000, "\(filename) rendered non-empty PNG")
        try png.write(to: dirURL.appendingPathComponent(filename))
    }
}
