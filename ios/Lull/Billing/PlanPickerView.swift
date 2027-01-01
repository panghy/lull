import SwiftUI

/// Plan Picker used both in first-run onboarding (`.planPicker` step) and as an in-app upgrade sheet.
struct PlanPickerContent: View {
    @Bindable var billing: BillingManager
    var isOnboarding: Bool
    var source: PaywallSource
    var isOwner: Bool = true
    var ownerName: String? = nil
    var now: () -> Date = { Date() }
    var calendar: Calendar? = nil
    var locale: Locale? = nil
    var onSelectManaged: (BillingTier, BillingCadence) async -> Void
    var onSelectBYOK: (BillingCadence) async -> Void
    var onRestore: () async -> Void
    var onContinueFree: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.calendar) private var envCalendar
    @Environment(\.locale) private var envLocale

    @State private var cadence: BillingCadence
    @State private var selectedTier: BillingTier
    @State private var viewTracked = false

    init(
        billing: BillingManager,
        isOnboarding: Bool,
        source: PaywallSource,
        isOwner: Bool = true,
        ownerName: String? = nil,
        initialCadence: BillingCadence = .annual,
        initialTier: BillingTier = .standard,
        now: @escaping () -> Date = { Date() },
        calendar: Calendar? = nil,
        locale: Locale? = nil,
        onSelectManaged: @escaping (BillingTier, BillingCadence) async -> Void,
        onSelectBYOK: @escaping (BillingCadence) async -> Void,
        onRestore: @escaping () async -> Void,
        onContinueFree: (() -> Void)? = nil
    ) {
        self.billing = billing
        self.isOnboarding = isOnboarding
        self.source = source
        self.isOwner = isOwner
        self.ownerName = ownerName
        self.now = now
        self.calendar = calendar
        self.locale = locale
        self.onSelectManaged = onSelectManaged
        self.onSelectBYOK = onSelectBYOK
        self.onRestore = onRestore
        self.onContinueFree = onContinueFree
        _cadence = State(initialValue: initialCadence)
        _selectedTier = State(initialValue: initialTier)
    }

    private var busy: Bool { billing.purchasing || billing.restoring }
    private var effectiveCalendar: Calendar { calendar ?? envCalendar }
    private var effectiveLocale: Locale { locale ?? envLocale }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepTitle(
                title: isOnboarding ? "Choose your plan" : "Resume AI planning",
                subtitle: Self.subtitleText
            )

            Picker("Billing period", selection: $cadence) {
                Text("Monthly").tag(BillingCadence.monthly)
                Text("Annual").tag(BillingCadence.annual)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("planPicker.cadence")

            VStack(spacing: 12) {
                planCard(
                    tier: .standard,
                    title: "Standard",
                    summary: "Fast, reliable everyday AI planning & chat",
                    trialText: Self.standardSubline(for: billing.product(tier: .standard, cadence: cadence)),
                    fallbackPrice: cadence == .annual ? "$119.99" : "$12.99",
                    id: "planPicker.standard"
                )
                planCard(
                    tier: .pro,
                    title: "Pro",
                    summary: "Deeper reasoning for tough nights, transitions, and chat",
                    trialText: Self.proSubline,
                    fallbackPrice: cadence == .annual ? "$239.99" : "$24.99",
                    id: "planPicker.pro"
                )
            }

            if !isOwner {
                Text(OwnerOnly.note(ownerName: ownerName))
                    .font(Theme.ui(14)).foregroundStyle(Theme.sand)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("planPicker.ownerOnly")
            }

            if let err = billing.error {
                Text(err).font(Theme.ui(14)).foregroundStyle(Theme.coral)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("planPicker.error")
            }

            VStack(spacing: 12) {
                Button {
                    Telemetry.shared.track(.paywallPlanTapped(source: source, tier: selectedTier, period: cadence))
                    Task { await onSelectManaged(selectedTier, cadence) }
                } label: {
                    HStack(spacing: 8) {
                        if billing.purchasing { ProgressView() }
                        Text(primaryButtonTitle)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .buttonStyle(BigButtonStyle(filled: true))
                .disabled(!isOwner || busy)
                .accessibilityIdentifier("planPicker.subscribe")
                .layoutProbe("planPicker.subscribe")

                if let billingLineText {
                    Text(billingLineText)
                        .font(Theme.ui(17, weight: .regular))
                        .foregroundStyle(Theme.text)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("planPicker.billingLine")
                        .layoutProbe("planPicker.billingLine")
                }
            }

            VStack(spacing: 10) {
                if Self.showsBYOK(source: source) {
                    Button {
                        Telemetry.shared.track(.paywallPlanTapped(source: source, tier: .byok, period: cadence))
                        Task { await onSelectBYOK(cadence) }
                    } label: {
                        Text(byokLinkLabel)
                            .font(Theme.ui(14, weight: .medium))
                            .foregroundStyle(isOwner ? Theme.lavender : Theme.textDim)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(!isOwner || busy)
                    .accessibilityIdentifier("planPicker.byok")
                }

                if let onContinueFree {
                    Button {
                        Telemetry.shared.track(.paywallPlanTapped(source: source, tier: .free, period: nil))
                        onContinueFree()
                    } label: {
                        Text("Continue free (manual logging)")
                            .font(Theme.ui(14))
                            .foregroundStyle(Theme.textDim)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("planPicker.free")
                }

                Button {
                    Task { await onRestore() }
                } label: {
                    HStack(spacing: 6) {
                        if billing.restoring { ProgressView().controlSize(.mini) }
                        Text("Restore Purchases")
                    }
                    .font(Theme.ui(14))
                    .foregroundStyle(Theme.textDim)
                }
                .disabled(!isOwner || busy)
                .accessibilityIdentifier("planPicker.restore")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)

            VStack(alignment: .leading, spacing: 8) {
                Text(Self.finePrintModelsText)
                    .font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("planPicker.opaqueModelsNote")
                Text(BillingCopy.autoRenewalDisclosure)
                    .font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Link("Privacy Policy", destination: BillingCopy.privacyURL)
                    Link("Terms of Use", destination: BillingCopy.termsURL)
                }
                .font(Theme.ui(12, weight: .medium)).foregroundStyle(Theme.lavender)
                Text(BillingCopy.nonMedicalDisclosure)
                    .font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("planPicker.nonMedicalDisclosure")
            }
            .padding(.top, 6)
        }
        .onAppear {
            guard !viewTracked else { return }
            viewTracked = true
            Telemetry.shared.track(.paywallViewed(source: source, period: cadence))
        }
        .task { await billing.loadProducts() }
    }

    // MARK: - Copy & visibility rules (pure functions)

    static let subtitleText = BillingCopy.paywallSubtitle
    static let finePrintModelsText = BillingCopy.opaqueModelsNote
    static let proSubline = "Cancel anytime"

    /// BYOK is shown ONLY when opened from Settings → Subscription; hidden in onboarding, Home, and Chat.
    static func showsBYOK(source: PaywallSource) -> Bool {
        source == .settings
    }

    private var primaryButtonTitle: String {
        Self.primaryTitle(tier: selectedTier, product: billing.product(tier: selectedTier, cadence: cadence))
    }

    private var billingLineText: String? {
        let fallback = selectedTier == .standard ? (cadence == .annual ? "$119.99" : "$12.99") : nil
        return Self.billingLine(
            tier: selectedTier,
            cadence: cadence,
            product: billing.product(tier: selectedTier, cadence: cadence),
            fallbackPrice: fallback,
            now: now(),
            calendar: effectiveCalendar,
            locale: effectiveLocale
        )
    }

    private var byokLinkLabel: String {
        let product = billing.product(tier: .byok, cadence: cadence)
        let price = product?.displayPrice ?? (cadence == .annual ? "$19.99" : "$1.99")
        let savings = cadence == .annual ? billing.annualSavingsPercent(for: .byok) : nil
        return Self.byokLinkText(price: price, cadence: cadence, savingsPercent: savings, product: product)
    }

    static func primaryTitle(tier: BillingTier, product: BillingProductInfo?) -> String {
        if tier != .pro,
           let product,
           product.hasIntroFreeTrial,
           let duration = product.resolvedTrialPeriod?.durationText {
            return "Try \(tier.displayName) free for \(duration)"
        }
        return "Subscribe to \(tier.displayName)"
    }

    /// Apple Guideline 3.1.2 billing disclosure directly under the primary CTA for trial-eligible managed plans.
    /// Hidden (`nil`) when not trial-eligible, when Pro is selected, or when the StoreKit intro offer period is unavailable.
    static func billingLine(
        tier: BillingTier,
        cadence: BillingCadence,
        product: BillingProductInfo?,
        fallbackPrice: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String? {
        guard tier != .pro,
              let product,
              product.hasIntroFreeTrial,
              let period = product.resolvedTrialPeriod else {
            return nil
        }
        let price = product.displayPrice.isEmpty ? (fallbackPrice ?? "") : product.displayPrice
        guard !price.isEmpty else { return nil }
        let cancelBy = formatCancelByDate(period.cancelByDate(from: now, calendar: calendar), calendar: calendar, locale: locale)
        return "Free for \(period.durationText), then \(price)/\(cadence.billingLineUnit). Cancel anytime in Settings before \(cancelBy) and you won't be charged."
    }

    static func formatCancelByDate(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.locale = locale
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return style.format(date)
    }

    static func standardSubline(for product: BillingProductInfo?) -> String {
        if let product, product.hasIntroFreeTrial {
            return product.introTrialDescription ?? product.resolvedTrialPeriod?.cardDescription ?? "Free trial"
        }
        return "Cancel anytime"
    }

    static func byokLinkText(price: String, cadence: BillingCadence, savingsPercent: Int?, product: BillingProductInfo?) -> String {
        var parts = ["BYOK", "\(price)\(cadence.shortSuffix)"]
        if let savingsPercent { parts.append("Save \(savingsPercent)%") }
        if let product, product.hasIntroFreeTrial {
            parts.append(product.introTrialDescription ?? product.resolvedTrialPeriod?.cardDescription ?? "Free trial")
        }
        return "Bring your own OpenRouter key (\(parts.joined(separator: " · ")))"
    }

    private func displayPrice(for tier: BillingTier, fallback: String) -> String {
        billing.product(tier: tier, cadence: cadence)?.displayPrice ?? fallback
    }

    @ViewBuilder
    private func planCard(
        tier: BillingTier,
        title: String,
        summary: String,
        trialText: String,
        fallbackPrice: String,
        id: String
    ) -> some View {
        let selected = selectedTier == tier
        let price = displayPrice(for: tier, fallback: fallbackPrice)
        let savings = cadence == .annual ? billing.annualSavingsPercent(for: tier) : nil

        Button { selectedTier = tier } label: {
            VStack(alignment: .leading, spacing: 8) {
                if Theme.stacksRows(dynamicTypeSize) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(Theme.display(22, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(price)\(cadence.shortSuffix)")
                            .font(Theme.ui(17, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if let savings {
                            Text("Save \(savings)%")
                                .font(Theme.ui(12, weight: .semibold))
                                .foregroundStyle(Theme.sun)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("\(id).savings")
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(title).font(Theme.display(22, weight: .semibold)).foregroundStyle(Theme.text)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(price)\(cadence.shortSuffix)")
                                .font(Theme.ui(17, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            if let savings {
                                Text("Save \(savings)%")
                                    .font(Theme.ui(12, weight: .semibold))
                                    .foregroundStyle(Theme.sun)
                                    .accessibilityIdentifier("\(id).savings")
                            }
                        }
                    }
                }
                Text(summary)
                    .font(Theme.ui(14))
                    .foregroundStyle(Theme.textDim)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(trialText)
                    .font(Theme.ui(13, weight: .medium))
                    .foregroundStyle(Theme.lavender)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(selected ? Theme.cardHi : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(selected ? Theme.lavender : Theme.line, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// Modal upgrade sheet launched from Home, Chat, Settings, or Transition Grace banner.
struct PlanPickerSheet: View {
    @Bindable var billing: BillingManager
    var isOwner: Bool
    var ownerName: String?
    var source: PaywallSource
    var now: () -> Date = { Date() }
    var calendar: Calendar? = nil
    var locale: Locale? = nil
    var onSuccess: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                PlanPickerContent(
                    billing: billing,
                    isOnboarding: false,
                    source: source,
                    isOwner: isOwner,
                    ownerName: ownerName,
                    now: now,
                    calendar: calendar,
                    locale: locale,
                    onSelectManaged: { tier, cadence in
                        if await billing.purchase(tier: tier, cadence: cadence, source: source) {
                            onSuccess?()
                            dismiss()
                        }
                    },
                    onSelectBYOK: { cadence in
                        if await billing.purchase(tier: .byok, cadence: cadence, source: source) {
                            onSuccess?()
                            dismiss()
                        }
                    },
                    onRestore: {
                        if await billing.restorePurchases() {
                            onSuccess?()
                            dismiss()
                        }
                    }
                )
                .padding(.horizontal, 24).padding(.bottom, 30)
            }
            .background(Backdrop())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not now") { dismiss() }.accessibilityIdentifier("planPicker.close")
                }
            }
        }
        .presentationDetents([.large])
    }
}
