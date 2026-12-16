import SwiftUI

/// Plan Picker used both in first-run onboarding (`.planPicker` step) and as an in-app upgrade sheet.
struct PlanPickerContent: View {
    @Bindable var billing: BillingManager
    var isOnboarding: Bool
    var source: PaywallSource
    var isOwner: Bool = true
    var ownerName: String? = nil
    var onSelectManaged: (BillingTier, BillingCadence) async -> Void
    var onSelectBYOK: (BillingCadence) async -> Void
    var onRestore: () async -> Void
    var onContinueFree: (() -> Void)? = nil

    @State private var cadence: BillingCadence = .annual
    @State private var selectedTier: BillingTier = .standard
    @State private var viewTracked = false

    private var busy: Bool { billing.purchasing || billing.restoring }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepTitle(
                title: isOnboarding ? "Choose your plan" : "Resume AI planning",
                subtitle: BillingCopy.opaqueModelsNote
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
                    trialText: "Upgrade anytime",
                    fallbackPrice: cadence == .annual ? "$239.99" : "$24.99",
                    id: "planPicker.pro"
                )
            }

            if !isOwner {
                Text(OwnerOnly.note(ownerName: ownerName))
                    .font(Theme.ui(14)).foregroundStyle(Theme.sand)
                    .accessibilityIdentifier("planPicker.ownerOnly")
            }

            if let err = billing.error {
                Text(err).font(Theme.ui(14)).foregroundStyle(Theme.coral)
                    .accessibilityIdentifier("planPicker.error")
            }

            PrimaryButton(
                title: primaryButtonTitle,
                busy: billing.purchasing,
                id: "planPicker.subscribe"
            ) {
                Telemetry.shared.track(.paywallPlanTapped(source: source, tier: selectedTier, period: cadence))
                Task { await onSelectManaged(selectedTier, cadence) }
            }
            .disabled(!isOwner || busy)

            VStack(spacing: 10) {
                Button {
                    Telemetry.shared.track(.paywallPlanTapped(source: source, tier: .byok, period: cadence))
                    Task { await onSelectBYOK(cadence) }
                } label: {
                    Text(byokLinkLabel)
                        .font(Theme.ui(14, weight: .medium))
                        .foregroundStyle(isOwner ? Theme.lavender : Theme.textDim)
                        .multilineTextAlignment(.center)
                }
                .disabled(!isOwner || busy)
                .accessibilityIdentifier("planPicker.byok")

                if let onContinueFree {
                    Button {
                        Telemetry.shared.track(.paywallPlanTapped(source: source, tier: .free, period: nil))
                        onContinueFree()
                    } label: {
                        Text("Continue free (manual logging)")
                            .font(Theme.ui(14))
                            .foregroundStyle(Theme.textDim)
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
                Text(BillingCopy.autoRenewalDisclosure)
                    .font(Theme.ui(12)).foregroundStyle(Theme.textDim)
                HStack(spacing: 14) {
                    Link("Privacy Policy", destination: BillingCopy.privacyURL)
                    Link("Terms of Use", destination: BillingCopy.termsURL)
                }
                .font(Theme.ui(12, weight: .medium)).foregroundStyle(Theme.lavender)
                Text(BillingCopy.nonMedicalDisclosure)
                    .font(Theme.ui(12)).foregroundStyle(Theme.textDim)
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

    private var primaryButtonTitle: String {
        Self.primaryTitle(tier: selectedTier, product: billing.product(tier: selectedTier, cadence: cadence))
    }

    private var byokLinkLabel: String {
        let product = billing.product(tier: .byok, cadence: cadence)
        let price = product?.displayPrice ?? (cadence == .annual ? "$19.99" : "$1.99")
        let savings = cadence == .annual ? billing.annualSavingsPercent(for: .byok) : nil
        return Self.byokLinkText(price: price, cadence: cadence, savingsPercent: savings, product: product)
    }

    static func primaryTitle(tier: BillingTier, product: BillingProductInfo?) -> String {
        if let product, product.hasIntroFreeTrial {
            let trial = product.introTrialDescription ?? "free trial"
            return "Start \(trial)"
        }
        return "Subscribe to \(tier.displayName)"
    }

    static func standardSubline(for product: BillingProductInfo?) -> String {
        if let product, product.hasIntroFreeTrial {
            return product.introTrialDescription ?? "Free trial"
        }
        return "Cancel anytime"
    }

    static func byokLinkText(price: String, cadence: BillingCadence, savingsPercent: Int?, product: BillingProductInfo?) -> String {
        var parts = ["BYOK", "\(price)\(cadence.shortSuffix)"]
        if let savingsPercent { parts.append("Save \(savingsPercent)%") }
        if let product, product.hasIntroFreeTrial {
            parts.append(product.introTrialDescription ?? "Free trial")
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
                Text(summary).font(Theme.ui(14)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                Text(trialText).font(Theme.ui(13, weight: .medium)).foregroundStyle(Theme.lavender)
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

/// Modal upgrade sheet launched from Home, Chat, or Transition Grace banner.
struct PlanPickerSheet: View {
    @Bindable var billing: BillingManager
    var isOwner: Bool
    var ownerName: String?
    var source: PaywallSource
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
