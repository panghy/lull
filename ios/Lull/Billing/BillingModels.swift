import Foundation

enum BillingTier: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case free, byok, standard, pro

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BillingTier(rawValue: raw) ?? .free
    }

    var isManaged: Bool { self == .standard || self == .pro }
    var isActive: Bool { self != .free }

    var displayName: String {
        switch self {
        case .free: "Free"
        case .byok: "BYOK"
        case .standard: "Standard"
        case .pro: "Pro"
        }
    }
}

enum BillingCadence: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case monthly, annual

    var displayName: String {
        switch self {
        case .monthly: "Monthly"
        case .annual: "Annual"
        }
    }

    var shortSuffix: String {
        switch self {
        case .monthly: "/mo"
        case .annual: "/yr"
        }
    }

    var billingLineUnit: String {
        switch self {
        case .monthly: "month"
        case .annual: "year"
        }
    }
}

enum BillingSource: String, Codable, Equatable, Hashable, Sendable {
    case override
    case subscription
    case transitionGrace = "transition_grace"
    case free

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BillingSource(rawValue: raw) ?? .free
    }
}

enum BillingStatusKind: String, Codable, Equatable, Hashable, Sendable {
    case active
    case trial
    case gracePeriod = "grace_period"
    case expired
    case revoked
    case transitionGrace = "transition_grace"
    case complimentary
    case free

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BillingStatusKind(rawValue: raw) ?? .free
    }
}

enum BillingProductID {
    static let byokMonthly = "baby.lull.sub.byok.monthly"
    static let byokAnnual = "baby.lull.sub.byok.annual"
    static let standardMonthly = "baby.lull.sub.standard.monthly"
    static let standardAnnual = "baby.lull.sub.standard.annual"
    static let proMonthly = "baby.lull.sub.pro.monthly"
    static let proAnnual = "baby.lull.sub.pro.annual"

    static let all: [String] = [
        standardMonthly, standardAnnual,
        proMonthly, proAnnual,
        byokMonthly, byokAnnual,
    ]

    static func tier(for productID: String) -> BillingTier? {
        switch productID {
        case byokMonthly, byokAnnual: .byok
        case standardMonthly, standardAnnual: .standard
        case proMonthly, proAnnual: .pro
        default: nil
        }
    }

    static func cadence(for productID: String) -> BillingCadence? {
        switch productID {
        case byokMonthly, standardMonthly, proMonthly: .monthly
        case byokAnnual, standardAnnual, proAnnual: .annual
        default: nil
        }
    }

    static func productID(tier: BillingTier, cadence: BillingCadence) -> String? {
        switch (tier, cadence) {
        case (.byok, .monthly): byokMonthly
        case (.byok, .annual): byokAnnual
        case (.standard, .monthly): standardMonthly
        case (.standard, .annual): standardAnnual
        case (.pro, .monthly): proMonthly
        case (.pro, .annual): proAnnual
        case (.free, _): nil
        }
    }

    static func hasFreeTrial(tier: BillingTier) -> Bool {
        tier == .standard || tier == .byok
    }
}

/// Authoritative billing status from `GET /api/billing/status` and `POST /api/billing/sync`.
struct BillingStatusDTO: Codable, Equatable, Hashable, Sendable {
    var tier: BillingTier
    var source: BillingSource
    var status: BillingStatusKind
    var cadence: BillingCadence?
    var productId: String?
    var autoRenewProductId: String?
    var currentPeriodEnd: Date?
    var graceExpiresAt: Date?
    var transitionGraceUntil: Date?
    var isPayer: Bool
    var payerName: String?
    var payerMemberId: String? = nil
    var isComplimentary: Bool
    var overrideReason: String?
    var showBillingGraceBanner: Bool
    var showTransitionGraceBanner: Bool
    var pendingByokKeyNeeded: Bool
    var byokKeyNeeded: Bool
    var appAccountToken: String?
    var steppedDown: Bool
    var environment: String?
    /// LUL-7: the owner opted in to the family's own OpenRouter key on Standard / Pro. Separate from `tier` (still `.standard` / `.pro`).
    /// Older servers omit it: decoded as false, so Model & key stays hidden.
    var preferByok: Bool = false

    var isActive: Bool { tier.isActive }
    var isManaged: Bool { tier.isManaged }
    var isFree: Bool { tier == .free }
    var appAccountTokenUUID: UUID? { appAccountToken.flatMap(UUID.init(uuidString:)) }

    static let free = BillingStatusDTO(
        tier: .free, source: .free, status: .free, cadence: nil,
        productId: nil, autoRenewProductId: nil, currentPeriodEnd: nil,
        graceExpiresAt: nil, transitionGraceUntil: nil,
        isPayer: false, payerName: nil, isComplimentary: false, overrideReason: nil,
        showBillingGraceBanner: false, showTransitionGraceBanner: false,
        pendingByokKeyNeeded: false, byokKeyNeeded: false,
        appAccountToken: nil, steppedDown: false, environment: nil
    )

    static func freeWithToken(_ token: String) -> BillingStatusDTO {
        var s = BillingStatusDTO.free
        s.appAccountToken = token
        return s
    }

    static func sample(
        tier: BillingTier,
        cadence: BillingCadence? = .monthly,
        status: BillingStatusKind? = nil,
        isPayer: Bool = true,
        payerName: String? = "Clement",
        isComplimentary: Bool = false,
        overrideReason: String? = nil,
        showBillingGraceBanner: Bool = false,
        showTransitionGraceBanner: Bool = false,
        transitionGraceUntil: Date? = nil,
        steppedDown: Bool = false,
        appAccountToken: String? = "6ba7b810-9dad-11d1-80b4-00c04fd430c8",
        preferByok: Bool = false
    ) -> BillingStatusDTO {
        let resolvedStatus: BillingStatusKind = status ?? (isComplimentary ? .complimentary : (tier == .free ? .free : .active))
        let resolvedSource: BillingSource = isComplimentary ? .override : (resolvedStatus == .transitionGrace ? .transitionGrace : (tier == .free ? .free : .subscription))
        let productID = (resolvedSource == .subscription && cadence != nil) ? BillingProductID.productID(tier: tier, cadence: cadence!) : nil
        return BillingStatusDTO(
            tier: tier,
            source: resolvedSource,
            status: resolvedStatus,
            cadence: resolvedSource == .subscription ? cadence : nil,
            productId: productID,
            autoRenewProductId: productID,
            currentPeriodEnd: resolvedSource == .subscription ? Date().addingTimeInterval(30 * 86_400) : nil,
            graceExpiresAt: showBillingGraceBanner ? Date().addingTimeInterval(16 * 86_400) : nil,
            transitionGraceUntil: transitionGraceUntil,
            isPayer: isPayer && resolvedSource == .subscription,
            payerName: resolvedSource == .subscription ? payerName : nil,
            isComplimentary: isComplimentary,
            overrideReason: overrideReason ?? (isComplimentary ? "founder" : nil),
            showBillingGraceBanner: showBillingGraceBanner,
            showTransitionGraceBanner: showTransitionGraceBanner,
            pendingByokKeyNeeded: false,
            byokKeyNeeded: false,
            appAccountToken: appAccountToken,
            steppedDown: steppedDown,
            environment: resolvedSource == .subscription ? "sandbox" : nil,
            preferByok: preferByok
        )
    }
}

extension BillingStatusDTO {
    private enum CodingKeys: String, CodingKey {
        case tier, source, status, cadence, productId, autoRenewProductId, currentPeriodEnd, graceExpiresAt, transitionGraceUntil
        case isPayer, payerName, payerMemberId, isComplimentary, overrideReason, showBillingGraceBanner, showTransitionGraceBanner
        case pendingByokKeyNeeded, byokKeyNeeded, appAccountToken, steppedDown, environment, preferByok
    }

    /// Decodes v1.0 payloads too: `preferByok` is absent there and reads as false.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tier = try c.decode(BillingTier.self, forKey: .tier)
        source = try c.decode(BillingSource.self, forKey: .source)
        status = try c.decode(BillingStatusKind.self, forKey: .status)
        cadence = try c.decodeIfPresent(BillingCadence.self, forKey: .cadence)
        productId = try c.decodeIfPresent(String.self, forKey: .productId)
        autoRenewProductId = try c.decodeIfPresent(String.self, forKey: .autoRenewProductId)
        currentPeriodEnd = try c.decodeIfPresent(Date.self, forKey: .currentPeriodEnd)
        graceExpiresAt = try c.decodeIfPresent(Date.self, forKey: .graceExpiresAt)
        transitionGraceUntil = try c.decodeIfPresent(Date.self, forKey: .transitionGraceUntil)
        isPayer = try c.decode(Bool.self, forKey: .isPayer)
        payerName = try c.decodeIfPresent(String.self, forKey: .payerName)
        payerMemberId = try c.decodeIfPresent(String.self, forKey: .payerMemberId)
        isComplimentary = try c.decode(Bool.self, forKey: .isComplimentary)
        overrideReason = try c.decodeIfPresent(String.self, forKey: .overrideReason)
        showBillingGraceBanner = try c.decode(Bool.self, forKey: .showBillingGraceBanner)
        showTransitionGraceBanner = try c.decode(Bool.self, forKey: .showTransitionGraceBanner)
        pendingByokKeyNeeded = try c.decode(Bool.self, forKey: .pendingByokKeyNeeded)
        byokKeyNeeded = try c.decode(Bool.self, forKey: .byokKeyNeeded)
        appAccountToken = try c.decodeIfPresent(String.self, forKey: .appAccountToken)
        steppedDown = try c.decode(Bool.self, forKey: .steppedDown)
        environment = try c.decodeIfPresent(String.self, forKey: .environment)
        preferByok = try c.decodeIfPresent(Bool.self, forKey: .preferByok) ?? false
    }
}

struct BillingSyncRequest: Encodable, Equatable, Sendable {
    var signedTransactionInfo: String
    var signedRenewalInfo: String
}

/// StoreKit introductory free-trial duration, decoupled from `Product.SubscriptionPeriod` for pure-function testing.
struct BillingTrialPeriod: Equatable, Hashable, Sendable {
    enum Unit: String, Equatable, Hashable, Sendable {
        case day, week, month, year
    }

    var unit: Unit
    var value: Int

    /// Human-readable duration for paywall CTA and Apple Guideline 3.1.2 billing line (e.g. "7 days", "14 days", "1 month").
    /// StoreKit encodes a 7-day trial as `.week(1)`; normalize weeks to days (`value * 7`) to match the card subline.
    var durationText: String {
        switch unit {
        case .day:
            return value == 1 ? "1 day" : "\(value) days"
        case .week:
            let days = value * 7
            return days == 1 ? "1 day" : "\(days) days"
        case .month:
            return value == 1 ? "1 month" : "\(value) months"
        case .year:
            return value == 1 ? "1 year" : "\(value) years"
        }
    }

    /// Card subline wording (e.g. "7-day free trial", "1-month free trial").
    var cardDescription: String {
        switch unit {
        case .day: return "\(value)-day free trial"
        case .week: return "\(value * 7)-day free trial"
        case .month: return "\(value)-month free trial"
        case .year: return "\(value)-year free trial"
        }
    }

    /// Trial end date minus 1 day (24 hours, Apple's cancel-by rule).
    func cancelByDate(from start: Date, calendar: Calendar = .current) -> Date {
        let trialEnd: Date
        switch unit {
        case .day:
            trialEnd = calendar.date(byAdding: .day, value: value, to: start) ?? start.addingTimeInterval(Double(value) * 86_400)
        case .week:
            trialEnd = calendar.date(byAdding: .day, value: value * 7, to: start) ?? start.addingTimeInterval(Double(value * 7) * 86_400)
        case .month:
            trialEnd = calendar.date(byAdding: .month, value: value, to: start) ?? start.addingTimeInterval(Double(value * 30) * 86_400)
        case .year:
            trialEnd = calendar.date(byAdding: .year, value: value, to: start) ?? start.addingTimeInterval(Double(value * 365) * 86_400)
        }
        return calendar.date(byAdding: .day, value: -1, to: trialEnd) ?? trialEnd.addingTimeInterval(-86_400)
    }

    /// Parses a StoreKit trial description like "7-day free trial" or "1-month free trial" when `introTrialPeriod` was not supplied.
    static func parse(from description: String?) -> BillingTrialPeriod? {
        guard let description else { return nil }
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let firstToken = trimmed.split(separator: " ").first.map(String.init) ?? trimmed
        let parts = firstToken.split(separator: "-", maxSplits: 1).map(String.init)
        guard parts.count == 2, let value = Int(parts[0]), value > 0 else { return nil }
        switch parts[1] {
        case "day", "days": return BillingTrialPeriod(unit: .day, value: value)
        case "week", "weeks": return BillingTrialPeriod(unit: .week, value: value)
        case "month", "months": return BillingTrialPeriod(unit: .month, value: value)
        case "year", "years": return BillingTrialPeriod(unit: .year, value: value)
        default: return nil
        }
    }
}

struct BillingProductInfo: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var tier: BillingTier
    var cadence: BillingCadence
    var price: Decimal
    var displayPrice: String
    var hasIntroFreeTrial: Bool
    var introTrialDescription: String?
    var introTrialPeriod: BillingTrialPeriod? = nil

    var resolvedTrialPeriod: BillingTrialPeriod? {
        introTrialPeriod ?? BillingTrialPeriod.parse(from: introTrialDescription)
    }
}

enum BillingPricing {
    /// Dynamically computes the rounded annual savings percentage from StoreKit `Product.price` values.
    static func annualSavingsPercent(monthlyPrice: Decimal, annualPrice: Decimal) -> Int? {
        let yearlyAtMonthly = monthlyPrice * 12
        guard yearlyAtMonthly > 0, annualPrice > 0, annualPrice < yearlyAtMonthly else { return nil }
        let savings = NSDecimalNumber(decimal: (yearlyAtMonthly - annualPrice) / yearlyAtMonthly).doubleValue
        let pct = Int((savings * 100).rounded())
        return pct > 0 ? pct : nil
    }
}

enum BillingCopy {
    static let nonMedicalDisclosure = "Lull is a sleep planning and tracking tool, not medical advice. Always consult your pediatrician for medical concerns."
    static let payerExitWarning = "You're paying for this family's Lull plan. Leaving/deleting won't cancel your Apple subscription — manage it in Apple Settings. AI planning will pause for the remaining family after 7 days."
    static let removePayerWarning = "They're paying for this family's Lull plan. Removing them detaches their subscription right away — AI planning will stay active for 7 days so an owner can subscribe."
    static let duplicateSubscriptionWarning = "You still have an active personal Lull subscription. This family is already covered — cancel your personal subscription in Apple Settings to avoid duplicate billing."
    static let autoRenewalDisclosure = "Subscriptions renew automatically unless canceled at least 24 hours before the end of the current period. Manage or cancel anytime in Apple Account Settings."
    /// LUL-7 optional BYOK on Standard / Pro (neutral copy: no payment links or credit purchase prompts, Guideline 3.1.1).
    static let preferByokToggle = "Use my own OpenRouter key"
    static let preferByokConsent = "When enabled, AI calls use your OpenRouter account and follow your OpenRouter privacy settings instead of Lull's managed zero-data-retention routing."
    static let switchBackToIncludedAI = "Switch back to Lull's included AI"
    /// The confirmation before turning optional BYOK off with a key saved: a native title, message and destructive button.
    static let switchBackAlertTitle = "Switch back to Lull's included AI?"
    static let switchBackAlertMessage = "Your saved OpenRouter key will be permanently deleted from Lull's server."
    static let deleteKeyAndSwitchBack = "Delete Key & Switch Back"
    static let optionalByokKeyNeeded = "AI planning is paused until you connect your OpenRouter key. You can also switch back to Lull's included AI."
    static func optionalByokCaregiverNote(ownerName: String?) -> String {
        "Ask \(ownerName ?? "the family's owner") to check the OpenRouter key or switch back to Lull's included AI."
    }
    static let paywallSubtitle = "Lull plans naps and bedtime around your baby's real day and adjusts as you log. One plan covers up to 6 caregivers."
    static let opaqueModelsNote = "Lull selects and continuously upgrades the underlying AI models."

    static let privacyURL = URL(string: "https://lull.family/privacy")!
    static let termsURL = URL(string: "https://lull.family/terms")!
    static let supportURL = URL(string: "https://lull.family/support")!
    /// Settings → About → "Rate Lull on the App Store": the App Store's write-a-review page (LUL-8).
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6844405353?action=write-review")!
    static let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!
}
