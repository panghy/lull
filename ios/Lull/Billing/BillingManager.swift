import Foundation
import Observation
import StoreKit

struct StoreKitReceiptPayload: Sendable {
    var signedTransactionInfo: String
    var signedRenewalInfo: String
    var finish: @Sendable () async -> Void
}

enum StoreKitPurchaseOutcome: Sendable {
    case purchased(StoreKitReceiptPayload)
    case pending
    case userCancelled
}

@MainActor
protocol StoreKitBackend: AnyObject {
    func loadProducts() async throws -> [BillingProductInfo]
    func purchase(productID: String, appAccountToken: UUID?) async throws -> StoreKitPurchaseOutcome
    func restoreAndCollectLatest() async throws -> StoreKitReceiptPayload?
    func startTransactionUpdates(_ onUpdate: @escaping @MainActor (StoreKitReceiptPayload) async -> Void) -> Task<Void, Never>
}

/// Real StoreKit 2 backend used on devices and simulators running against App Store / StoreKit Configuration.
@MainActor
final class LiveStoreKitBackend: StoreKitBackend {
    private var cachedProducts: [String: Product] = [:]

    func loadProducts() async throws -> [BillingProductInfo] {
        let fetched = try await Product.products(for: BillingProductID.all)
        var out: [BillingProductInfo] = []
        for p in fetched {
            cachedProducts[p.id] = p
            guard let tier = BillingProductID.tier(for: p.id), let cadence = BillingProductID.cadence(for: p.id) else { continue }
            let intro = p.subscription?.introductoryOffer
            let eligible = (intro?.paymentMode == .freeTrial) ? (await p.subscription?.isEligibleForIntroOffer ?? false) : false
            let period: BillingTrialPeriod? = eligible ? Self.trialPeriod(intro) : nil
            let trialText: String? = eligible ? (period?.cardDescription ?? "Free trial") : nil
            out.append(BillingProductInfo(
                id: p.id,
                tier: tier,
                cadence: cadence,
                price: p.price,
                displayPrice: p.displayPrice,
                hasIntroFreeTrial: eligible,
                introTrialDescription: trialText,
                introTrialPeriod: period
            ))
        }
        return out
    }

    func purchase(productID: String, appAccountToken: UUID?) async throws -> StoreKitPurchaseOutcome {
        let product: Product
        if let cached = cachedProducts[productID] {
            product = cached
        } else {
            _ = try await loadProducts()
            guard let loaded = cachedProducts[productID] else {
                throw StoreKitBackendError.productUnavailable
            }
            product = loaded
        }
        var options: Set<Product.PurchaseOption> = []
        if let appAccountToken {
            options.insert(.appAccountToken(appAccountToken))
        }
        let result = try await product.purchase(options: options)
        switch result {
        case .success(let verification):
            guard let renewalJWS = await Self.renewalJWS(for: product, verification: verification) else {
                throw StoreKitBackendError.renewalInfoUnavailable
            }
            let payload = StoreKitReceiptPayload(
                signedTransactionInfo: verification.jwsRepresentation,
                signedRenewalInfo: renewalJWS,
                finish: {
                    if case .verified(let tx) = verification {
                        await tx.finish()
                    }
                }
            )
            return .purchased(payload)
        case .pending:
            return .pending
        case .userCancelled:
            return .userCancelled
        @unknown default:
            return .userCancelled
        }
    }

    func restoreAndCollectLatest() async throws -> StoreKitReceiptPayload? {
        try await StoreKit.AppStore.sync()
        if cachedProducts.isEmpty {
            _ = try? await loadProducts()
        }
        var best: (rank: Int, date: Date, verification: VerificationResult<Transaction>, productID: String)?
        for await verification in Transaction.currentEntitlements {
            let tx: Transaction
            switch verification {
            case .verified(let t): tx = t
            case .unverified(let t, _): tx = t
            }
            guard let tier = BillingProductID.tier(for: tx.productID) else { continue }
            let rank: Int = switch tier { case .pro: 3; case .standard: 2; case .byok: 1; case .free: 0 }
            if best == nil || rank > best!.rank || (rank == best!.rank && tx.purchaseDate > best!.date) {
                best = (rank, tx.purchaseDate, verification, tx.productID)
            }
        }
        guard let best else { return nil }
        let product = cachedProducts[best.productID]
        guard let renewalJWS = await Self.renewalJWS(for: product, verification: best.verification) else {
            throw StoreKitBackendError.renewalInfoUnavailable
        }
        return StoreKitReceiptPayload(
            signedTransactionInfo: best.verification.jwsRepresentation,
            signedRenewalInfo: renewalJWS,
            finish: {
                if case .verified(let tx) = best.verification {
                    await tx.finish()
                }
            }
        )
    }

    func startTransactionUpdates(_ onUpdate: @escaping @MainActor (StoreKitReceiptPayload) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            for await verification in Transaction.updates {
                guard let self else { break }
                let tx: Transaction
                switch verification {
                case .verified(let t): tx = t
                case .unverified(let t, _): tx = t
                }
                guard BillingProductID.all.contains(tx.productID) else { continue }
                if self.cachedProducts[tx.productID] == nil {
                    _ = try? await self.loadProducts()
                }
                guard let renewalJWS = await Self.renewalJWS(for: self.cachedProducts[tx.productID], verification: verification) else {
                    // Leave transaction unfinished so StoreKit retries when subscription status is ready.
                    continue
                }
                let payload = StoreKitReceiptPayload(
                    signedTransactionInfo: verification.jwsRepresentation,
                    signedRenewalInfo: renewalJWS,
                    finish: {
                        if case .verified(let verifiedTx) = verification {
                            await verifiedTx.finish()
                        }
                    }
                )
                await onUpdate(payload)
            }
        }
    }

    private static func renewalJWS(for product: Product?, verification: VerificationResult<Transaction>) async -> String? {
        let tx: Transaction
        switch verification {
        case .verified(let t): tx = t
        case .unverified(let t, _): tx = t
        }
        if let direct = await tx.subscriptionStatus {
            return direct.renewalInfo.jwsRepresentation
        }
        guard let statuses = try? await product?.subscription?.status else { return nil }
        guard let matching = statuses.first(where: { s in
            switch s.transaction {
            case .verified(let t): t.originalID == tx.originalID
            case .unverified(let t, _): t.originalID == tx.originalID
            }
        }) else { return nil }
        return matching.renewalInfo.jwsRepresentation
    }

    private static func trialPeriod(_ offer: Product.SubscriptionOffer?) -> BillingTrialPeriod? {
        guard let offer, offer.paymentMode == .freeTrial else { return nil }
        let total = offer.period.value * max(1, offer.periodCount)
        guard total > 0 else { return nil }
        switch offer.period.unit {
        case .day: return BillingTrialPeriod(unit: .day, value: total)
        case .week: return BillingTrialPeriod(unit: .week, value: total)
        case .month: return BillingTrialPeriod(unit: .month, value: total)
        case .year: return BillingTrialPeriod(unit: .year, value: total)
        @unknown default: return nil
        }
    }
}

enum StoreKitBackendError: Error {
    case productUnavailable
    case renewalInfoUnavailable
}

/// Deterministic StoreKit backend for `LULL_MOCK=1` and unit tests.
@MainActor
final class MockStoreKitBackend: StoreKitBackend {
    var catalog: [BillingProductInfo] = MockStoreKitBackend.defaultCatalog
    var lastPurchaseProductID: String?
    var lastPurchaseAppAccountToken: UUID?
    var purchaseCancelled = false
    var purchasePending = false
    var restorableReceipt: (tx: String, renewal: String)?
    private(set) var finishCallCount = 0

    static let defaultCatalog: [BillingProductInfo] = [
        BillingProductInfo(id: BillingProductID.standardMonthly, tier: .standard, cadence: .monthly, price: Decimal(string: "12.99")!, displayPrice: "$12.99", hasIntroFreeTrial: true, introTrialDescription: "7-day free trial", introTrialPeriod: BillingTrialPeriod(unit: .week, value: 1)),
        BillingProductInfo(id: BillingProductID.standardAnnual, tier: .standard, cadence: .annual, price: Decimal(string: "119.99")!, displayPrice: "$119.99", hasIntroFreeTrial: true, introTrialDescription: "7-day free trial", introTrialPeriod: BillingTrialPeriod(unit: .week, value: 1)),
        BillingProductInfo(id: BillingProductID.proMonthly, tier: .pro, cadence: .monthly, price: Decimal(string: "24.99")!, displayPrice: "$24.99", hasIntroFreeTrial: false, introTrialDescription: nil, introTrialPeriod: nil),
        BillingProductInfo(id: BillingProductID.proAnnual, tier: .pro, cadence: .annual, price: Decimal(string: "239.99")!, displayPrice: "$239.99", hasIntroFreeTrial: false, introTrialDescription: nil, introTrialPeriod: nil),
        BillingProductInfo(id: BillingProductID.byokMonthly, tier: .byok, cadence: .monthly, price: Decimal(string: "1.99")!, displayPrice: "$1.99", hasIntroFreeTrial: true, introTrialDescription: "7-day free trial", introTrialPeriod: BillingTrialPeriod(unit: .week, value: 1)),
        BillingProductInfo(id: BillingProductID.byokAnnual, tier: .byok, cadence: .annual, price: Decimal(string: "19.99")!, displayPrice: "$19.99", hasIntroFreeTrial: true, introTrialDescription: "7-day free trial", introTrialPeriod: BillingTrialPeriod(unit: .week, value: 1)),
    ]

    static func catalog(introOfferEligible: Bool) -> [BillingProductInfo] {
        guard !introOfferEligible else { return defaultCatalog }
        return defaultCatalog.map { item in
            var copy = item
            copy.hasIntroFreeTrial = false
            copy.introTrialDescription = nil
            copy.introTrialPeriod = nil
            return copy
        }
    }

    func loadProducts() async throws -> [BillingProductInfo] { catalog }

    func purchase(productID: String, appAccountToken: UUID?) async throws -> StoreKitPurchaseOutcome {
        lastPurchaseProductID = productID
        lastPurchaseAppAccountToken = appAccountToken
        if purchaseCancelled { return .userCancelled }
        if purchasePending { return .pending }
        let tx = "mock-tx-\(productID)"
        let rn = "mock-rn-\(productID)"
        restorableReceipt = (tx, rn)
        return .purchased(StoreKitReceiptPayload(
            signedTransactionInfo: tx,
            signedRenewalInfo: rn,
            finish: { [weak self] in
                await MainActor.run { self?.finishCallCount += 1 }
            }
        ))
    }

    func restoreAndCollectLatest() async throws -> StoreKitReceiptPayload? {
        guard let r = restorableReceipt else { return nil }
        return StoreKitReceiptPayload(
            signedTransactionInfo: r.tx,
            signedRenewalInfo: r.renewal,
            finish: { [weak self] in
                await MainActor.run { self?.finishCallCount += 1 }
            }
        )
    }

    func startTransactionUpdates(_ onUpdate: @escaping @MainActor (StoreKitReceiptPayload) async -> Void) -> Task<Void, Never> {
        Task {}
    }
}

/// Coordinates StoreKit 2 products, purchases, restores, `Transaction.updates`, and server entitlement status.
@MainActor @Observable
final class BillingManager {
    private(set) var status: BillingStatusDTO?
    private(set) var products: [BillingProductInfo] = []
    private(set) var loadingProducts = false
    private(set) var purchasing = false
    private(set) var restoring = false
    var error: String?

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let backend: StoreKitBackend
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var wasFree = false

    /// Called when authoritative billing status confirms `.free` (lapsed or never subscribed) so stale plan & local reminders clear.
    @ObservationIgnored var onBecameFree: (() -> Void)?
    @ObservationIgnored var onStatusChanged: ((BillingStatusDTO) -> Void)?
    @ObservationIgnored var onUnauthorized: (() -> Void)?
    @ObservationIgnored var telemetry: Telemetry = .shared

    init(api: APIClient, backend: StoreKitBackend = LiveStoreKitBackend()) {
        self.api = api
        self.backend = backend
    }

    var tier: BillingTier { status?.tier ?? .free }
    var isActive: Bool { status?.isActive ?? false }
    /// True only when the server has explicitly reported `free` (never blocks on an offline launch or older server).
    var isFree: Bool { status?.isFree == true }
    var isManaged: Bool { status?.isManaged == true }
    var isPayer: Bool { status?.isPayer == true }
    var payerName: String? { status?.payerName }
    var payerMemberId: String? { status?.payerMemberId }
    var hasSubscriptionPayer: Bool { status?.source == .subscription }

    func product(tier: BillingTier, cadence: BillingCadence) -> BillingProductInfo? {
        products.first { $0.tier == tier && $0.cadence == cadence }
    }

    /// Computes annual savings dynamically from loaded StoreKit `Product.price` values for the given tier.
    func annualSavingsPercent(for tier: BillingTier) -> Int? {
        guard let monthly = product(tier: tier, cadence: .monthly),
              let annual = product(tier: tier, cadence: .annual) else { return nil }
        return BillingPricing.annualSavingsPercent(monthlyPrice: monthly.price, annualPrice: annual.price)
    }

    func loadProducts() async {
        guard !loadingProducts else { return }
        loadingProducts = true
        defer { loadingProducts = false }
        if let loaded = try? await backend.loadProducts(), !loaded.isEmpty {
            products = loaded
        }
    }

    func refreshStatus() async {
        do {
            let next = try await api.billingStatus()
            apply(next)
        } catch let e as APIError where e == .unauthorized {
            onUnauthorized?()
        } catch let e as APIError where AppStore.isNotFound(e) {
            // Older server without billing routes: keep status nil so nothing locks out.
        } catch {
            // Offline or transient error: preserve last known status.
        }
    }

    @discardableResult
    func purchase(tier: BillingTier, cadence: BillingCadence, source: PaywallSource = .settings) async -> Bool {
        guard let productID = BillingProductID.productID(tier: tier, cadence: cadence) else { return false }
        telemetry.track(.purchaseStarted(source: source, tier: tier, period: cadence))
        let cancelled = { (reason: PurchaseCancelReason) in
            self.telemetry.track(.purchaseCancelled(source: source, tier: tier, period: cadence, reason: reason))
        }
        error = nil
        purchasing = true
        defer { purchasing = false }

        if status?.appAccountToken == nil {
            await refreshStatus()
        }

        do {
            let outcome = try await backend.purchase(productID: productID, appAccountToken: status?.appAccountTokenUUID)
            switch outcome {
            case .purchased(let payload):
                let next = try await api.syncBilling(signedTransactionInfo: payload.signedTransactionInfo,
                                                     signedRenewalInfo: payload.signedRenewalInfo)
                await payload.finish()
                apply(next)
                telemetry.track(.purchaseCompleted(source: source, tier: tier, period: cadence, isTrial: next.status == .trial))
                return true
            case .pending:
                error = "Your purchase is pending approval. Lull will activate your plan as soon as Apple confirms it."
                cancelled(.pending)
                return false
            case .userCancelled:
                cancelled(.userCancelled)
                return false
            }
        } catch {
            self.error = Self.message(for: error)
            cancelled(.failed)
            return false
        }
    }

    @discardableResult
    func restorePurchases() async -> Bool {
        error = nil
        restoring = true
        defer { restoring = false }
        do {
            guard let payload = try await backend.restoreAndCollectLatest() else {
                error = "No active Lull subscription was found for this Apple Account."
                return false
            }
            let next = try await api.syncBilling(signedTransactionInfo: payload.signedTransactionInfo,
                                                 signedRenewalInfo: payload.signedRenewalInfo)
            await payload.finish()
            apply(next)
            if !next.isActive {
                error = "Your previous Lull subscription is no longer active."
                return false
            }
            return true
        } catch {
            self.error = Self.message(for: error)
            return false
        }
    }

    func startListening() {
        guard updatesTask == nil else { return }
        updatesTask = backend.startTransactionUpdates { [weak self] payload in
            guard let self else { return }
            do {
                let next = try await self.api.syncBilling(signedTransactionInfo: payload.signedTransactionInfo,
                                                          signedRenewalInfo: payload.signedRenewalInfo)
                await payload.finish()
                self.apply(next)
            } catch {
                // Leave transaction unfinished so StoreKit retries on next launch.
            }
        }
    }

    func stopListening() {
        updatesTask?.cancel()
        updatesTask = nil
    }

    func reset() {
        stopListening()
        status = nil
        wasFree = false
        error = nil
    }

    private func apply(_ next: BillingStatusDTO) {
        status = next
        wasFree = next.isFree
        if next.isFree { onBecameFree?() }
        onStatusChanged?(next)
    }

    static func message(for error: Error) -> String {
        if let sk = error as? StoreKitBackendError, sk == .renewalInfoUnavailable {
            return "Apple subscription status is still updating. Try again in a moment."
        }
        if let e = error as? APIError {
            if e == .offline { return "No connection. Check your connection and try again." }
            switch e.code {
            case "owner_required":
                return "Only the family's owner can start or restore a subscription."
            case "family_sharing_not_supported":
                return "Apple Family Sharing isn't supported for Lull plans. One subscription already covers up to 6 caregivers in your Lull family."
            case "subscription_owned_by_another_account":
                return "This Apple subscription is already linked to another Apple Account."
            case "billing_verification_unavailable":
                return "Apple verification is temporarily unavailable. Your purchase is safe — try again in a moment."
            default:
                return "Could not confirm your subscription right now. Try again in a moment."
            }
        }
        return "Could not complete the purchase. Try again in a moment."
    }
}
