import SwiftUI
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

    static func isOn(_ s: UNAuthorizationStatus) -> Bool { s == .authorized || s == .provisional || s == .ephemeral }

    /// Nap and bedtime limits: should/must put down, should/must wake, and the bedtime itself.
    static func limits(_ plan: PlanDTO) -> [Date] {
        var out: [Date] = []
        for r in plan.rows where r.kind == PlanKind.nap || r.kind == PlanKind.bedtime {
            if let g = r.gradient { out += [g.idealDown, g.mustDownBy, g.shouldWakeBy, g.mustWakeBy].compactMap { $0 } }
            if r.kind == PlanKind.bedtime { out.append(r.likely) }
        }
        return out
    }

    /// The must-wake and must-down limits that passed after `since` (the Not now), up to `now`.
    static func missedLimits(_ plan: PlanDTO, since: Date, now: Date) -> [Limit] {
        var out: [Limit] = []
        for r in plan.rows where r.kind == PlanKind.nap || r.kind == PlanKind.bedtime {
            if let d = r.gradient?.mustWakeBy, d > since, d <= now { out.append(Limit(kind: .wakeBy, date: d)) }
            if let d = r.gradient?.mustDownBy, d > since, d <= now { out.append(Limit(kind: .downBy, date: d)) }
        }
        return out.sorted { $0.date < $1.date }
    }

    static func decide(now: Date, auth: UNAuthorizationStatus, plan: PlanDTO?, state: State, onboardingSession: Bool,
                       higherPriorityShowing: Bool = false) -> Decision {
        guard !onboardingSession, !higherPriorityShowing, !state.granted, !isOn(auth), state.notNowCount < 2, let plan else { return .hidden }
        let upcoming = limits(plan).contains { $0 > now && $0 < now.addingTimeInterval(window) }
        guard state.notNowCount == 1 else { return upcoming ? .standard : .hidden }
        guard let last = state.lastNotNow else { return .hidden }
        if now.timeIntervalSince(last) >= snooze { return upcoming ? .standard : .hidden }
        // inside the 7 days: only the one earlier re-show, for a limit that passed while this phone had reminders off
        let missed = missedLimits(plan, since: last, now: now)
        if let shown = state.missedShownFor { return missed.first { $0.date == shown }.map(Decision.missed) ?? .hidden }
        return missed.last.map(Decision.missed) ?? .hidden
    }

    static func title() -> String { "Turn on reminders" }
    @MainActor static func body(_ b: BabyRef) -> String { "Get a nudge before \(b.possessiveName) next nap and bedtime, even with the app closed." }
    @MainActor static func missedBody(_ b: BabyRef, _ l: Limit) -> String {
        "You missed a reminder for \(b.possessiveName) \(Fmt.time(l.date)) \(l.kind == .wakeBy ? "wake-by" : "down-by"). Turn on reminders?"
    }
}

/// The hint's behaviour on one phone: what it remembers, and what Turn on and Not now do.
@MainActor @Observable final class RemindersHintModel {
    static let defaultsKey = "lull.remindersHint.v1"
    /// The phone's notification permission as last read; nil until the first read (the hint stays hidden).
    private(set) var auth: UNAuthorizationStatus?
    private(set) var state = RemindersHint.State()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let authStatus: () async -> UNAuthorizationStatus
    @ObservationIgnored private let requestPermission: () async -> Bool
    @ObservationIgnored private let registerForPush: () -> Void
    @ObservationIgnored private let openSettings: () -> Void

    init(defaults: UserDefaults, clock: @escaping () -> Date,
         authStatus: @escaping () async -> UNAuthorizationStatus,
         requestPermission: @escaping () async -> Bool,
         registerForPush: @escaping () -> Void,
         openSettings: @escaping () -> Void) {
        self.defaults = defaults; self.clock = clock; self.authStatus = authStatus
        self.requestPermission = requestPermission; self.registerForPush = registerForPush; self.openSettings = openSettings
        if let data = defaults.data(forKey: Self.defaultsKey), let s = try? JSONDecoder().decode(RemindersHint.State.self, from: data) { state = s }
    }

    private func save() { defaults.set(try? JSONEncoder().encode(state), forKey: Self.defaultsKey) }

    /// Reads the permission (at launch and whenever the app becomes active). Off before and on now means the person turned it on
    /// in iOS Settings: register for pushes and hide the hint for good.
    func refresh() async {
        let was = auth
        let now = await authStatus()
        auth = now
        if let was, !RemindersHint.isOn(was), RemindersHint.isOn(now) { grantedNow() }
    }

    private func grantedNow() {
        registerForPush()
        state.granted = true; save()
    }

    func turnOn() async {
        switch auth ?? .denied {
        case .notDetermined:
            if await requestPermission() { auth = await authStatus(); grantedNow() } else { auth = await authStatus() }
        case .authorized, .provisional, .ephemeral:
            grantedNow()
        default:
            openSettings()
        }
    }

    func notNow() {
        state.notNowCount += 1; state.lastNotNow = clock(); save()
    }

    func decision(plan: PlanDTO?, onboardingSession: Bool, higherPriorityShowing: Bool) -> RemindersHint.Decision {
        guard let auth else { return .hidden }
        return RemindersHint.decide(now: clock(), auth: auth, plan: plan, state: state, onboardingSession: onboardingSession,
                                    higherPriorityShowing: higherPriorityShowing)
    }

    /// The missed-limit wording is shown for one limit only: remember which.
    func shown(_ d: RemindersHint.Decision) {
        guard case .missed(let l) = d, state.missedShownFor == nil else { return }
        state.missedShownFor = l.date; save()
    }
}

/// LUL-108: the compact card, last in Home's notice spot (below the plan note and the notices). A decision, a question or the doctor
/// line on Home hides it.
struct RemindersHintCard: View {
    @Bindable var store: AppStore
    @Bindable var hint: RemindersHintModel
    @Environment(\.dynamicTypeSize) private var typeSize

    private var decision: RemindersHint.Decision {
        let higher = store.homeDecision(now: store.now) != nil || store.question.map { $0.expiresAt > store.now } == true
            || store.doctorNotice(on: .home) != nil
        return hint.decision(plan: store.plan, onboardingSession: store.onboardingPending || store.onboardedThisLaunch, higherPriorityShowing: higher)
    }

    var body: some View {
        let d = decision
        if d != .hidden {
            let b = store.ref
            let text: String = { if case .missed(let l) = d { return RemindersHint.missedBody(b, l) }; return RemindersHint.body(b) }()
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "bell.fill").foregroundStyle(Theme.sand).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(RemindersHint.title()).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.sand)
                        Text(text).font(Theme.ui(14)).foregroundStyle(Theme.sand).fixedSize(horizontal: false, vertical: true)
                    }
                    // the title and the body read as one element
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(RemindersHint.title()). \(text)")
                    .accessibilityIdentifier("remindersHint.text")
                }
                let buttons = Group {
                    Button("Turn on") { Task { await hint.turnOn() } }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .accessibilityLabel("Turn on reminders")
                        .accessibilityHint(hint.auth == .notDetermined ? "Asks to allow notifications" : "Opens iOS Settings")
                        .accessibilityIdentifier("remindersHint.turnOn")
                    Button("Not now") { hint.notNow() }
                        .buttonStyle(.bordered).tint(Theme.sand)
                        .accessibilityLabel("Not now")
                        .accessibilityHint("Hides this reminder for a week")
                        .accessibilityIdentifier("remindersHint.notNow")
                }
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) { buttons }
                } else {
                    HStack(spacing: 10) { buttons }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
            .accessibilityElement(children: .contain).accessibilityIdentifier("remindersHint")
            .onAppear { hint.shown(d) }
            .onChange(of: d) { _, new in hint.shown(new) }
        }
    }
}
