import Foundation
import UIKit

/// Where a plan picker was opened.
enum PaywallSource: String, Sendable { case onboarding, home, chat, settings }

enum SignInSource: String, Sendable { case signIn = "sign_in", joinInvite = "join_invite" }
enum BabyAddedSource: String, Sendable { case onboarding, addBaby = "add_baby" }
enum PurchaseCancelReason: String, Sendable { case userCancelled = "user_cancelled", pending, failed }
enum InviteShareMethod: String, Sendable { case qrDisplayed = "qr_displayed", shareLink = "share_link" }
enum FirstEventType: String, Sendable {
    case sleep, feedBottle = "feed_bottle", feedBreast = "feed_breast", diaper, cue, stir, settled, dayStart = "day_start", note, status
}
enum FirstEventSource: String, Sendable { case tap, chat, widget, onboarding }

/// The closed list of funnel events `POST /api/telemetry` accepts. Properties are enums and booleans only.
enum TelemetryEvent: Equatable, Sendable {
    case signInCompleted(source: SignInSource, isNewFamily: Bool)
    case onboardingStarted
    case babyAdded(source: BabyAddedSource)
    case paywallViewed(source: PaywallSource, period: BillingCadence)
    case paywallPlanTapped(source: PaywallSource, tier: BillingTier, period: BillingCadence?)
    case purchaseStarted(source: PaywallSource, tier: BillingTier, period: BillingCadence)
    case purchaseCompleted(source: PaywallSource, tier: BillingTier, period: BillingCadence, isTrial: Bool)
    case purchaseCancelled(source: PaywallSource, tier: BillingTier, period: BillingCadence, reason: PurchaseCancelReason)
    case firstEventLogged(type: FirstEventType, source: FirstEventSource)
    case qrInviteShared(method: InviteShareMethod)
    /// StoreKit's review prompt was asked for (LUL-8). No properties.
    case ratingPromptShown

    var name: String {
        switch self {
        case .signInCompleted: "sign_in_completed"
        case .onboardingStarted: "onboarding_started"
        case .babyAdded: "baby_added"
        case .paywallViewed: "paywall_viewed"
        case .paywallPlanTapped: "paywall_plan_tapped"
        case .purchaseStarted: "purchase_started"
        case .purchaseCompleted: "purchase_completed"
        case .purchaseCancelled: "purchase_cancelled"
        case .firstEventLogged: "first_event_logged"
        case .qrInviteShared: "qr_invite_shared"
        case .ratingPromptShown: "rating_prompt_shown"
        }
    }

    var properties: [String: TelemetryValue] {
        switch self {
        case let .signInCompleted(source, isNew): ["source": .string(source.rawValue), "is_new_family": .bool(isNew)]
        case .onboardingStarted: ["step": .string("baby")]
        case let .babyAdded(source): ["source": .string(source.rawValue)]
        case let .paywallViewed(source, period): ["source": .string(source.rawValue), "billing_period": .string(period.rawValue)]
        case let .paywallPlanTapped(source, tier, period):
            ["source": .string(source.rawValue), "tier": .string(tier.rawValue)].merging(period.map { ["billing_period": .string($0.rawValue)] } ?? [:]) { a, _ in a }
        case let .purchaseStarted(source, tier, period):
            ["source": .string(source.rawValue), "tier": .string(tier.rawValue), "billing_period": .string(period.rawValue)]
        case let .purchaseCompleted(source, tier, period, isTrial):
            ["source": .string(source.rawValue), "tier": .string(tier.rawValue), "billing_period": .string(period.rawValue), "is_trial": .bool(isTrial)]
        case let .purchaseCancelled(source, tier, period, reason):
            ["source": .string(source.rawValue), "tier": .string(tier.rawValue), "billing_period": .string(period.rawValue), "reason": .string(reason.rawValue)]
        case let .firstEventLogged(type, source): ["event_type": .string(type.rawValue), "source": .string(source.rawValue)]
        case let .qrInviteShared(method): ["method": .string(method.rawValue)]
        case .ratingPromptShown: [:]
        }
    }
}

enum TelemetryValue: Encodable, Equatable, Sendable {
    case string(String)
    case bool(Bool)

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .bool(let b): try c.encode(b)
        }
    }
}

/// Body of `POST /api/telemetry`.
struct TelemetryPayload: Encodable, Equatable, Sendable {
    var anonId: String
    var event: String
    var properties: [String: TelemetryValue]
    var appVersion: String?
    var osVersion: String?
}

/// Fire-and-forget funnel events. The id is random, kept on this phone, never sent anywhere else and replaced at sign-out,
/// so the server cannot link an event to a family, member or device. A failed send is dropped.
@MainActor
final class Telemetry {
    static let shared = Telemetry(defaults: .standard, enabled: false) { _ in }

    static let anonIdKey = "lull.telemetry.anonId"
    static let firstEventKey = "lull.telemetry.firstEventLogged"

    private let defaults: UserDefaults
    private(set) var enabled: Bool
    private var send: (TelemetryPayload) async throws -> Void
    private let appVersion: String?
    private let osVersion: String?
    private var inFlight: [UUID: Task<Void, Never>] = [:]

    init(defaults: UserDefaults, enabled: Bool, appVersion: String? = DeviceRegistrar.bundleBuild(),
         osVersion: String? = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
         send: @escaping (TelemetryPayload) async throws -> Void) {
        self.defaults = defaults; self.enabled = enabled; self.send = send
        self.appVersion = appVersion.flatMap { Self.matches($0, #"^[0-9A-Za-z._ ()-]{1,40}$"#) ? $0 : nil }
        self.osVersion = osVersion.flatMap { Self.matches($0, #"^(iOS|iPadOS) [0-9.]{1,16}$"#) ? $0 : nil }
    }

    /// Off in debug builds (unless `LULL_TELEMETRY_TEST=1`) and always off against the mock server.
    nonisolated static func isEnabled(debug: Bool, isMock: Bool, environment: [String: String]) -> Bool {
        if isMock { return false }
        return !debug || environment["LULL_TELEMETRY_TEST"] == "1"
    }

    func configure(enabled: Bool, send: @escaping (TelemetryPayload) async throws -> Void) {
        self.enabled = enabled; self.send = send
    }

    var anonId: String {
        if let id = defaults.string(forKey: Self.anonIdKey), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.anonIdKey)
        return id
    }

    /// Sign-out, account deletion, an expired session: the next account starts with a new id.
    func rotate() {
        defaults.removeObject(forKey: Self.anonIdKey)
        defaults.removeObject(forKey: Self.firstEventKey)
    }

    func payload(for event: TelemetryEvent) -> TelemetryPayload {
        TelemetryPayload(anonId: anonId, event: event.name, properties: event.properties, appVersion: appVersion, osVersion: osVersion)
    }

    func track(_ event: TelemetryEvent) {
        guard enabled else { return }
        let p = payload(for: event), send = self.send, key = UUID()
        inFlight[key] = Task { [weak self] in
            do { try await send(p) } catch {}
            self?.inFlight[key] = nil
        }
    }

    /// The first event this account logs on this phone (a decision is not one).
    func trackFirstEvent(type: String, source: String, onboarding: Bool) {
        guard enabled, !defaults.bool(forKey: Self.firstEventKey), let kind = FirstEventType(rawValue: type) else { return }
        defaults.set(true, forKey: Self.firstEventKey)
        let from: FirstEventSource = switch source {
        case _ where onboarding: .onboarding
        case "chat", "model": .chat
        case "widget", "siri", "watch": .widget
        default: .tap
        }
        track(.firstEventLogged(type: kind, source: from))
    }

    /// Waits for the sends in flight (tests).
    func drain() async {
        while let (key, task) = inFlight.first {
            await task.value
            inFlight[key] = nil
        }
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
}
