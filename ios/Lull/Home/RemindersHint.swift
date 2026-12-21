import Foundation
@preconcurrency import UserNotifications

/// LUL-108: the "Turn on reminders" hint on Home, for a phone with notifications off. This file is the pure rules.
nonisolated enum RemindersHint {
    struct Limit: Equatable {
        enum Kind: String, Codable { case wakeBy, downBy }
        var kind: Kind
        var date: Date
    }
    enum Decision: Equatable { case hidden, standard, missed(Limit) }

    /// What this phone remembers (per phone, not per family).
    struct State: Codable, Equatable {
        var notNowCount = 0
        var lastNotNow: Date?
        /// The must-limit the "You missed a reminder" wording was shown for (it is shown for one only).
        var missedShownFor: Date?
        /// Permission was granted through the hint: gone for good.
        var granted = false
    }

    static let window: TimeInterval = 3 * 3600
    static let snooze: TimeInterval = 7 * 24 * 3600

    static func decide(now: Date, auth: UNAuthorizationStatus, plan: PlanDTO?, state: State, onboardingSession: Bool,
                       higherPriorityShowing: Bool = false) -> Decision {
        .hidden
    }
}

/// The hint's behaviour on one phone: what it remembers, and what Turn on and Not now do.
@MainActor @Observable final class RemindersHintModel {
    private(set) var auth: UNAuthorizationStatus?
    private(set) var state = RemindersHint.State()

    init(defaults: UserDefaults, clock: @escaping () -> Date,
         authStatus: @escaping () async -> UNAuthorizationStatus,
         requestPermission: @escaping () async -> Bool,
         registerForPush: @escaping () -> Void,
         openSettings: @escaping () -> Void) {}

    func refresh() async {}
    func turnOn() async {}
    func notNow() {}
    func decision(plan: PlanDTO?, onboardingSession: Bool, higherPriorityShowing: Bool) -> RemindersHint.Decision { .hidden }
    func shown(_ d: RemindersHint.Decision) {}
}
