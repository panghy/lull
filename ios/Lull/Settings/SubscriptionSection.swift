import SwiftUI
import StoreKit

/// Pure presentation model for Settings → Subscription, shared by iPhone and iPad.
struct SubscriptionPresentation: Equatable {
    var planTitle: String
    var detailLine: String?
    var badge: String?
    var paidByLabel: String?
    var showsManageSubscriptions: Bool
    var showsSubscribeButton: Bool
    var subscribeTitle: String
    var steppedDownNote: String?
    var showsPendingByokKeyPrompt: Bool
    var showsByokKeyNeededPrompt: Bool
    var showsFounderDebug: Bool
    var ownerNote: String?

    init(status: BillingStatusDTO?, isOwner: Bool, ownerName: String?) {
        guard let s = status else {
            planTitle = "Checking plan…"
            detailLine = nil
            badge = nil
            paidByLabel = nil
            showsManageSubscriptions = false
            showsSubscribeButton = false
            subscribeTitle = "Subscribe"
            steppedDownNote = nil
            showsPendingByokKeyPrompt = false
            showsByokKeyNeededPrompt = false
            showsFounderDebug = false
            ownerNote = nil
            return
        }

        switch s.tier {
        case .free:
            planTitle = "Free"
            detailLine = "Manual logging"
        case .byok, .standard, .pro:
            planTitle = "Lull \(s.tier.displayName)"
            if s.isComplimentary {
                detailLine = nil
            } else if s.status == .transitionGrace {
                detailLine = "Transition grace"
            } else {
                var parts: [String] = []
                if let cadence = s.cadence { parts.append(cadence.displayName) }
                if s.status == .trial { parts.append("Free trial") }
                else if s.status == .gracePeriod && (s.isPayer || s.showBillingGraceBanner) { parts.append("Payment issue") }
                detailLine = parts.isEmpty ? nil : parts.joined(separator: " · ")
            }
        }

        badge = s.isComplimentary ? "Complimentary" : nil

        if s.isComplimentary {
            paidByLabel = nil
            showsManageSubscriptions = false
            showsSubscribeButton = false
            subscribeTitle = "Subscribe"
        } else if s.source == .subscription {
            showsManageSubscriptions = s.isPayer
            paidByLabel = s.isPayer ? nil : "Paid by \(s.payerName ?? "family owner")"
            showsSubscribeButton = false
            subscribeTitle = "Subscribe"
        } else {
            paidByLabel = nil
            showsManageSubscriptions = false
            showsSubscribeButton = isOwner
            subscribeTitle = s.status == .transitionGrace ? "Subscribe" : "Resume AI planning"
        }

        steppedDownNote = (s.isManaged && s.steppedDown)
            ? "High usage this month — using our faster model until your allowance refreshes."
            : nil

        showsPendingByokKeyPrompt = isOwner && s.pendingByokKeyNeeded
        showsByokKeyNeededPrompt = isOwner && s.byokKeyNeeded
        showsFounderDebug = s.overrideReason == "founder"
        ownerNote = (!isOwner && (s.isFree || s.status == .transitionGrace))
            ? OwnerOnly.note(ownerName: ownerName)
            : nil
    }
}

/// Settings → Subscription section (iPhone list & iPad split detail).
struct SubscriptionSection: View {
    @Bindable var billing: BillingManager
    var isOwner: Bool
    var ownerName: String?
    var onSubscribe: () -> Void
    var onConnectKey: () -> Void
    var onRestored: (() -> Void)? = nil

    @State private var showManageSubscriptions = false
    @State private var restoredBanner: String?

    private var presentation: SubscriptionPresentation {
        SubscriptionPresentation(status: billing.status, isOwner: isOwner, ownerName: ownerName)
    }

    var body: some View {
        let p = presentation
        Section {
            HStack(spacing: 12) {
                IconTile(symbol: "sparkles", tint: Theme.lavender)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(p.planTitle).font(Theme.ui(16, weight: .medium)).foregroundStyle(Theme.text)
                            .accessibilityIdentifier("subscription.planTitle")
                        if let badge = p.badge {
                            Text(badge)
                                .font(Theme.ui(11, weight: .semibold))
                                .foregroundStyle(Theme.bg)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Capsule().fill(Theme.lavender))
                                .accessibilityIdentifier("subscription.badge")
                        }
                    }
                    if let detail = p.detailLine {
                        Text(detail).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                            .accessibilityIdentifier("subscription.detail")
                    }
                }
                Spacer(minLength: 8)
                if let paidBy = p.paidByLabel {
                    Text(paidBy).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                        .accessibilityIdentifier("subscription.paidBy")
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("subscription.statusRow")

            if let note = p.steppedDownNote {
                Text(note)
                    .font(Theme.ui(13)).foregroundStyle(Theme.sand)
                    .accessibilityIdentifier("subscription.steppedDown")
            }

            if p.showsPendingByokKeyPrompt {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your plan switches to BYOK at renewal. Connect your OpenRouter key now so AI planning continues without interruption.")
                        .font(Theme.ui(13)).foregroundStyle(Theme.sand)
                    Button("Connect OpenRouter", action: onConnectKey)
                        .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender)
                        .accessibilityIdentifier("subscription.pendingByokConnect")
                }
            }

            if p.showsByokKeyNeededPrompt {
                VStack(alignment: .leading, spacing: 8) {
                    Text("AI planning is paused until an OpenRouter key is connected for your BYOK plan. Manual logging stays active.")
                        .font(Theme.ui(13)).foregroundStyle(Theme.sand)
                    Button("Connect OpenRouter", action: onConnectKey)
                        .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.lavender)
                        .accessibilityIdentifier("subscription.byokConnect")
                }
            }

            if p.showsManageSubscriptions {
                Button { showManageSubscriptions = true } label: {
                    HStack {
                        Text("Manage Subscription").foregroundStyle(Theme.text)
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim)
                    }
                }
                .accessibilityIdentifier("subscription.manage")
            }

            if p.showsSubscribeButton {
                Button(action: onSubscribe) {
                    Text(p.subscribeTitle).font(Theme.ui(16, weight: .semibold)).foregroundStyle(Theme.lavender)
                }
                .accessibilityIdentifier("subscription.subscribe")
            }

            if isOwner && billing.status?.isComplimentary != true {
                Button {
                    restoredBanner = nil
                    Task {
                        if await billing.restorePurchases() {
                            restoredBanner = "Subscription restored."
                            onRestored?()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if billing.restoring { ProgressView().controlSize(.small) }
                        Text("Restore Purchases").foregroundStyle(Theme.text)
                    }
                }
                .disabled(billing.restoring || billing.purchasing)
                .accessibilityIdentifier("subscription.restore")
            }

            if let restoredBanner {
                Text(restoredBanner).font(Theme.ui(13)).foregroundStyle(Theme.lavender)
                    .accessibilityIdentifier("subscription.restored")
            }

            if let err = billing.error {
                Text(err).font(Theme.ui(13)).foregroundStyle(Theme.coral)
                    .accessibilityIdentifier("subscription.error")
            }

            if let ownerNote = p.ownerNote {
                Text(ownerNote).font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    .accessibilityIdentifier("subscription.ownerNote")
            }
        } header: {
            SettingsGlass.header("Subscription", id: "subscription")
        } footer: {
            Text("One subscription covers your whole family (up to 6 caregivers). Manual logging and history stay free forever.")
                .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
        }
        .settingsCard()
        .manageSubscriptionsSheet(isPresented: $showManageSubscriptions)
    }
}
