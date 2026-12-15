import SwiftUI
import StoreKit

/// Payer-only 16-day Billing Grace Period banner: keeps AI active while prompting the payer to update payment.
struct BillingGraceBanner: View {
    @State private var showManageSubscriptions = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "creditcard.trianglebadge.exclamationmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.sand)
            VStack(alignment: .leading, spacing: 2) {
                Text("Payment issue — AI planning is still active")
                    .font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Update your payment method in Apple Settings to avoid an interruption.")
                    .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 8)
            Button("Update") { showManageSubscriptions = true }
                .font(Theme.ui(14, weight: .semibold))
                .foregroundStyle(Theme.bg)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(Theme.sand))
                .accessibilityIdentifier("billingGraceBanner.update")
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.sand.opacity(0.45)))
        .manageSubscriptionsSheet(isPresented: $showManageSubscriptions)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("billingGraceBanner")
    }
}

/// 7-day transition grace banner shown to remaining family members after a paying member leaves.
struct TransitionGraceBanner: View {
    var until: Date?
    var now: Date
    var isOwner: Bool
    var ownerName: String?
    var onSubscribe: () -> Void

    private var daysText: String {
        guard let until else { return "soon" }
        let days = max(1, Int(ceil(until.timeIntervalSince(now) / 86_400)))
        return days == 1 ? "in 1 day" : "in \(days) days"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.sand)
            VStack(alignment: .leading, spacing: 2) {
                Text("AI planning pauses \(daysText)")
                    .font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(isOwner
                     ? "The previous payer left this family. Subscribe to keep AI planning active."
                     : "The previous payer left. Ask \(ownerName ?? "the family's owner") to subscribe.")
                    .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 8)
            if isOwner {
                Button("Subscribe", action: onSubscribe)
                    .font(Theme.ui(14, weight: .semibold))
                    .foregroundStyle(Theme.bg)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(Theme.lavender))
                    .accessibilityIdentifier("transitionGraceBanner.subscribe")
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.sand.opacity(0.45)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transitionGraceBanner")
    }
}

/// Calm Home pill shown in free/lapsed mode: manual logging stays free forever; one tap opens the plan picker.
struct FreeModeHomePill: View {
    var isOwner: Bool
    var ownerName: String?
    var onResume: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.lavender)
            if isOwner {
                Text("Manual logging is active")
                    .font(Theme.ui(14)).foregroundStyle(Theme.textDim)
                Spacer(minLength: 8)
                Button("Resume AI planning", action: onResume)
                    .font(Theme.ui(14, weight: .semibold))
                    .foregroundStyle(Theme.bg)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(Theme.lavender))
                    .accessibilityIdentifier("homeResumeAI")
            } else {
                Text("AI planning is paused. Ask \(ownerName ?? "the family's owner") to resume.")
                    .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                Spacer(minLength: 4)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("freeModePill")
    }
}

/// Calm read-only Chat footer shown in free/lapsed mode so past messages stay readable.
struct FreeModeChatBar: View {
    var isOwner: Bool
    var ownerName: String?
    var onResume: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI chat is paused")
                    .font(Theme.ui(14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(isOwner
                     ? "Past messages stay here. Start a plan to chat with Lull again."
                     : "Past messages stay here. Ask \(ownerName ?? "the family's owner") to resume.")
                    .font(Theme.ui(13)).foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 8)
            if isOwner {
                Button("Resume AI planning", action: onResume)
                    .font(Theme.ui(14, weight: .semibold))
                    .foregroundStyle(Theme.bg)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Capsule().fill(Theme.lavender))
                    .accessibilityIdentifier("chatResumeAI")
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line))
        .padding(.horizontal, 16).padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chatFreeBanner")
    }
}
