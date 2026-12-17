import Foundation
import SwiftUI
import UIKit

// LUL-8: Apple's own review prompt, at two calm moments only, at most twice in the app's life. No "Are you enjoying Lull?"
// question first: StoreKit's prompt is asked directly (App Store Review Guideline 5.6). The permanent way to rate is
// Settings → About → "Rate Lull on the App Store" (`BillingCopy.writeReviewURL`), which never counts here.

/// The two moments a parent may be asked: a put-down at bedtime, and a calm morning wake.
enum RatingTrigger: String, Codable, Equatable, Sendable {
    /// A new sleep (no end yet) logged between 7:00 PM and 10:30 PM.
    case bedtimePutDown
    /// An overnight sleep ended (Awake), or Up for the day, between 7:00 AM and 10:30 AM.
    case calmMorningWake
}

/// Why the prompt was not shown. A suppression never counts as a prompt.
enum RatingSuppressionReason: String, Equatable, Sendable {
    case lifetimeCapReached
    case outsideCalmWindow
    case notEnoughActiveDays, notEnoughEvents, notEnoughNights
    case secondPromptCooldown, sameAppVersion
    case undoCapsuleVisible, recentUndo
    case recentError, planStale, replanNote, offline
    case overdue, recentStir, sick, feedRunning
    case notOnHome, sceneInactive, modalPresented
    case billingGrace, transitionGrace, byokKeyNeeded, trialEndingSoon
}

enum RatingPromptDecision: Equatable, Sendable {
    case eligible
    case suppressed(RatingSuppressionReason)
}

/// What this phone remembers about the prompt (`UserDefaults`, never sent anywhere).
struct RatingPromptState: Codable, Equatable, Sendable {
    /// Local `yyyy-MM-dd` days the app was opened or an entry was logged on (the newest `maxKeptDays` only).
    var activeCalendarDays: Set<String> = []
    /// 0, 1 or 2: the hard lifetime cap is 2.
    var promptCount = 0
    var lastPromptAt: Date?
    /// `CFBundleShortVersionString` of the last prompt ("1.1").
    var lastPromptVersion: String?
    /// The last Undo of a quick entry.
    var lastUndoAt: Date?
    /// The last sync failure, planner failure, 402 or unclean exit (crash).
    var lastErrorAt: Date?

    /// More than the 5 the first prompt needs, and small.
    static let maxKeptDays = 30

    mutating func recordPrompt(at date: Date, version: String?) {
        promptCount += 1
        lastPromptAt = date
        lastPromptVersion = version
    }

    mutating func recordActiveDay(_ date: Date, calendar: Calendar) {
        let key = RatingPromptGate.dayKey(date, calendar: calendar)
        guard !activeCalendarDays.contains(key) else { return }
        activeCalendarDays.insert(key)
        if activeCalendarDays.count > Self.maxKeptDays {
            // the keys sort as dates: drop the oldest
            activeCalendarDays = Set(activeCalendarDays.sorted().suffix(Self.maxKeptDays))
        }
    }
}

/// Everything on screen and in the account that makes a moment not calm. All must be clear.
struct RatingSuppressionFlags: Equatable, Sendable {
    /// The "… saved · Undo" capsule is showing.
    var undoCapsuleVisible = false
    var planStale = false
    var replanNote = false
    var offline = false
    /// A nap or bedtime is overdue, or a must-wake time has passed.
    var overdue = false
    /// The latest stir (Home's or a logged one).
    var lastStirAt: Date?
    /// The latest "sick" status logged.
    var lastSickAt: Date?
    /// A breast feed timer is running.
    var feedRunning = false
    var onHome = true
    var sceneActive = true
    /// A sheet, popover or alert is up.
    var modalPresented = false
    var billingGrace = false
    var transitionGrace = false
    var byokKeyNeeded = false
    /// When a trial ends (only while the status is a trial).
    var trialEndsAt: Date?

    /// The billing part, from the server's status.
    static func billing(_ s: BillingStatusDTO?, now: Date) -> RatingSuppressionFlags {
        var f = RatingSuppressionFlags()
        guard let s else { return f }
        f.billingGrace = s.status == .gracePeriod || s.showBillingGraceBanner
        f.transitionGrace = s.showTransitionGraceBanner
        f.byokKeyNeeded = s.byokKeyNeeded
        f.trialEndsAt = s.status == .trial ? s.currentPeriodEnd : nil
        return f
    }
}

/// The gate's inputs: all values, so a decision is a pure function of them.
struct RatingPromptInput: Equatable, Sendable {
    var now: Date
    var calendar: Calendar
    var trigger: RatingTrigger
    var currentAppVersion: String?
    var state: RatingPromptState
    /// Non-deleted caregiver entries in the log.
    var totalLoggedEvents: Int
    var completedNights: Int
    var suppressionFlags: RatingSuppressionFlags
    /// Local days of the logged entries (joined with `state.activeCalendarDays`).
    var eventDays: Set<String> = []
}

/// The pure gate: eligible, or why not.
enum RatingPromptGate {
    /// After a qualifying log, wait until the Undo capsule (`AppStore.savedLineSeconds`, 8 s) has gone.
    static let postLogDelay: TimeInterval = 11
    static let lifetimeCap = 2
    static let secondPromptCooldownDays = 50
    static let minActiveDays = 5
    static let minLoggedEvents = 15
    static let minCompletedNights = 2
    static let undoCooldown: TimeInterval = 10 * 60
    static let errorCooldown: TimeInterval = 48 * 3600
    static let stirCooldown: TimeInterval = 2 * 3600
    static let sickWindow: TimeInterval = 24 * 3600
    static let trialEndingWindow: TimeInterval = 24 * 3600
    /// A completed night: a finished sleep of 4 h or more that runs through the small hours (00:00–05:00).
    static let completedNightMinimum: TimeInterval = 4 * 3600

    /// Minutes after local midnight, both ends included: 19:00–22:30 and 07:00–10:30. Everything from 22:31 to 06:59 is out.
    static func window(for trigger: RatingTrigger) -> ClosedRange<Int> {
        switch trigger {
        case .bedtimePutDown: (19 * 60)...(22 * 60 + 30)
        case .calmMorningWake: (7 * 60)...(10 * 60 + 30)
        }
    }

    /// `now` is inside the trigger's calm window (local time, whole minutes).
    static func isInWindow(trigger: RatingTrigger, now: Date, calendar: Calendar) -> Bool {
        let c = calendar.dateComponents([.hour, .minute], from: now)
        return window(for: trigger).contains((c.hour ?? 0) * 60 + (c.minute ?? 0))
    }

    static func evaluate(_ i: RatingPromptInput) -> RatingPromptDecision {
        let s = i.state, now = i.now, f = i.suppressionFlags
        if s.promptCount >= lifetimeCap { return .suppressed(.lifetimeCapReached) }

        if !isInWindow(trigger: i.trigger, now: now, calendar: i.calendar) { return .suppressed(.outsideCalmWindow) }

        if s.promptCount == 0 {
            if s.activeCalendarDays.union(i.eventDays).count < minActiveDays { return .suppressed(.notEnoughActiveDays) }
            if i.totalLoggedEvents < minLoggedEvents { return .suppressed(.notEnoughEvents) }
            if i.completedNights < minCompletedNights { return .suppressed(.notEnoughNights) }
        } else {
            guard let last = s.lastPromptAt, now.timeIntervalSince(last) >= Double(secondPromptCooldownDays) * 86_400 else {
                return .suppressed(.secondPromptCooldown)
            }
            guard let current = i.currentAppVersion, isNewer(current, than: s.lastPromptVersion) else { return .suppressed(.sameAppVersion) }
        }

        if f.undoCapsuleVisible { return .suppressed(.undoCapsuleVisible) }
        if let u = s.lastUndoAt, now.timeIntervalSince(u) < undoCooldown { return .suppressed(.recentUndo) }
        if let e = s.lastErrorAt, now.timeIntervalSince(e) < errorCooldown { return .suppressed(.recentError) }
        if f.planStale { return .suppressed(.planStale) }
        if f.replanNote { return .suppressed(.replanNote) }
        if f.offline { return .suppressed(.offline) }
        if f.overdue { return .suppressed(.overdue) }
        if let st = f.lastStirAt, now.timeIntervalSince(st) < stirCooldown { return .suppressed(.recentStir) }
        if let sick = f.lastSickAt, now.timeIntervalSince(sick) < sickWindow { return .suppressed(.sick) }
        if f.feedRunning { return .suppressed(.feedRunning) }
        if !f.onHome { return .suppressed(.notOnHome) }
        if !f.sceneActive { return .suppressed(.sceneInactive) }
        if f.modalPresented { return .suppressed(.modalPresented) }
        if f.billingGrace { return .suppressed(.billingGrace) }
        if f.transitionGrace { return .suppressed(.transitionGrace) }
        if f.byokKeyNeeded { return .suppressed(.byokKeyNeeded) }
        if let end = f.trialEndsAt, end.timeIntervalSince(now) <= trialEndingWindow { return .suppressed(.trialEndingSoon) }
        return .eligible
    }

    /// "1.2" is newer than "1.1", "1.10" than "1.9"; nothing is newer than itself, and any version is newer than none.
    static func isNewer(_ v: String, than old: String?) -> Bool {
        guard let old else { return true }
        return v.compare(old, options: .numeric) == .orderedDescending
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Entries a caregiver logged: not deleted, not the planner's decisions.
    static func loggedEvents(_ events: [EventDTO]) -> [EventDTO] {
        events.filter { !$0.deleted && $0.type != EventKind.decision }
    }

    static func totalLoggedEvents(events: [EventDTO]) -> Int { loggedEvents(events).count }

    static func eventDays(events: [EventDTO], calendar: Calendar) -> Set<String> {
        Set(loggedEvents(events).map { dayKey($0.start, calendar: calendar) })
    }

    /// The sleep runs through some part of 00:00–05:00 local time.
    static func isOvernight(start: Date, end: Date, calendar: Calendar) -> Bool {
        var day = calendar.startOfDay(for: start)
        while day < end {
            if let smallHoursEnd = calendar.date(byAdding: .hour, value: 5, to: day), start < smallHoursEnd, end > day { return true }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return false }
            day = next
        }
        return false
    }

    static func completedNights(events: [EventDTO], calendar: Calendar) -> Int {
        events.filter { e in
            guard e.type == EventKind.sleep, !e.deleted, let end = e.end else { return false }
            return end.timeIntervalSince(e.start) >= completedNightMinimum && isOvernight(start: e.start, end: end, calendar: calendar)
        }.count
    }

    /// The store's part of the flags (the screen's part, tab, scene and sheets, is the coordinator's).
    static func liveFlags(store: AppStore, billing: BillingStatusDTO?, now: Date) -> RatingSuppressionFlags {
        var f = RatingSuppressionFlags.billing(billing, now: now)
        let h = store.home
        f.undoCapsuleVisible = store.visibleSaved(now: now) != nil
        f.planStale = store.planStaleShown
        f.replanNote = store.replanNote != nil
        f.offline = store.offlineLine.isShown
        f.overdue = OverdueSleep.find(home: h, plan: store.plan, now: now) != nil || OverdueWake.find(home: h, plan: store.plan, now: now) != nil
        let live = loggedEvents(store.events).filter { $0.start <= now }
        let stirs = live.filter { $0.type == EventKind.stir }.map(\.start) + [h.stirAt].compactMap { $0 }
        f.lastStirAt = stirs.max()
        f.lastSickAt = live.filter { $0.type == EventKind.status && $0.payload["kind"] == .string("sick") }.map(\.start).max()
        f.feedRunning = h.openFeed != nil
        return f
    }
}

/// What the coordinator reads from the app when it decides.
struct RatingPromptLiveInputs: Equatable, Sendable {
    var eventDays: Set<String>
    var totalLoggedEvents: Int
    var completedNights: Int
    var flags: RatingSuppressionFlags

    static func from(store: AppStore, billing: BillingStatusDTO?, now: Date) -> RatingPromptLiveInputs {
        RatingPromptLiveInputs(eventDays: RatingPromptGate.eventDays(events: store.events, calendar: store.calendar),
                               totalLoggedEvents: RatingPromptGate.totalLoggedEvents(events: store.events),
                               completedNights: RatingPromptGate.completedNights(events: store.events, calendar: store.calendar),
                               flags: RatingPromptGate.liveFlags(store: store, billing: billing, now: now))
    }
}

/// The state, kept in `UserDefaults`.
final class RatingPromptStore {
    static let stateKey = "lull.ratingPrompt.state"
    /// Set while the app is in the foreground: still set at the next launch means it did not leave cleanly (a crash).
    static let runningKey = "lull.ratingPrompt.running"

    let defaults: UserDefaults
    init(defaults: UserDefaults) { self.defaults = defaults }

    var state: RatingPromptState {
        get {
            guard let data = defaults.data(forKey: Self.stateKey), let s = try? JSONDecoder().decode(RatingPromptState.self, from: data) else {
                return RatingPromptState()
            }
            return s
        }
        set { if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.stateKey) } }
    }

    var running: Bool {
        get { defaults.bool(forKey: Self.runningKey) }
        set { defaults.set(newValue, forKey: Self.runningKey) }
    }

    func update(_ change: (inout RatingPromptState) -> Void) {
        var s = state
        change(&s)
        state = s
    }
}

/// Waits 11 s after a qualifying log, asks the gate again, and asks StoreKit only if it is still a calm moment on Home.
/// Anything that breaks the calm during the wait (Undo, another tab, a sheet, a stir, leaving the app) cancels it silently.
final class RatingPromptCoordinator {
    let store: RatingPromptStore
    var clock: () -> Date
    let calendar: Calendar
    let appVersion: String?
    private let sleep: (TimeInterval) async throws -> Void
    private let telemetry: Telemetry

    /// The app's live inputs (the log, Home, billing).
    var inputs: (() -> RatingPromptLiveInputs)?
    /// A sheet, popover or alert is up anywhere in the window.
    var isModalPresented: () -> Bool = { false }
    /// The review prompt: SwiftUI's `requestReview` (set by RootView only outside the mock server and tests), or a test's closure.
    /// Nil: nothing is ever scheduled.
    var review: (() -> Void)?
    /// Every qualifying log, whether or not it leads anywhere (tests).
    var onTrigger: ((RatingTrigger) -> Void)?

    private(set) var onHome = true
    private(set) var sceneActive = true
    private(set) var presentationOpen = false
    private(set) var pending: Task<Void, Never>?
    private var generation = 0

    init(store: RatingPromptStore, clock: @escaping () -> Date, calendar: Calendar, appVersion: String?,
         sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         telemetry: Telemetry = .shared) {
        self.store = store; self.clock = clock; self.calendar = calendar; self.appVersion = appVersion
        self.sleep = sleep; self.telemetry = telemetry
    }

    static var bundleVersion: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    /// StoreKit's prompt is never asked against the mock server or in a test run.
    nonisolated static func allowsSystemReview(isMock: Bool, environment: [String: String]) -> Bool {
        !isMock && environment["LULL_MOCK"] != "1" && environment["XCTestConfigurationFilePath"] == nil
    }

    // MARK: Events from the app

    /// At launch: a marker still set means the last run died while active (a crash). The marker is armed only while the scene
    /// is active, never here: a silent sync push launches the app in the background, and iOS evicting that process is not a crash.
    func launched() {
        if store.running { store.update { $0.lastErrorAt = clock() } }
        store.running = false
    }

    /// A bedtime put-down or a morning wake was just logged on this phone.
    func logged(_ trigger: RatingTrigger) {
        onTrigger?(trigger)
        noteActivity()
        cancel()
        guard review != nil else { return }
        // the moment of the log must be calm too, not only the moment 11 s later (18:59:52 is not bedtime)
        guard RatingPromptGate.isInWindow(trigger: trigger, now: clock(), calendar: calendar) else { return }
        generation += 1
        let gen = generation
        pending = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleep(RatingPromptGate.postLogDelay) } catch { return }
            guard !Task.isCancelled, gen == self.generation else { return }
            self.pending = nil
            self.fire(trigger)
        }
    }

    /// Any entry or a return to the app: today is an active day.
    func noteActivity() {
        let now = clock()
        let key = RatingPromptGate.dayKey(now, calendar: calendar)
        guard !store.state.activeCalendarDays.contains(key) else { return }
        store.update { $0.recordActiveDay(now, calendar: calendar) }
    }

    func undone() {
        store.update { $0.lastUndoAt = clock() }
        cancel()
    }

    func errorOccurred() {
        store.update { $0.lastErrorAt = clock() }
        cancel()
    }

    func cancel() {
        generation += 1
        pending?.cancel()
        pending = nil
    }

    func setOnHome(_ home: Bool) {
        onHome = home
        if !home { cancel() }
    }

    func presentationChanged(open: Bool) {
        presentationOpen = open
        if open { cancel() }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            sceneActive = true
            store.running = true   // armed only in the foreground
            noteActivity()
        case .background:
            sceneActive = false
            store.running = false   // a clean exit
            cancel()
        default:
            // inactive: the app switcher (where a swipe ends the app without a background phase) or a system alert
            sceneActive = false
            store.running = false
            cancel()
        }
    }

    // MARK: Deciding

    private func fire(_ trigger: RatingTrigger) {
        guard let review, let live = inputs?() else { return }
        let now = clock()
        var flags = live.flags
        flags.onHome = flags.onHome && onHome
        flags.sceneActive = flags.sceneActive && sceneActive
        flags.modalPresented = flags.modalPresented || presentationOpen || isModalPresented()
        let input = RatingPromptInput(now: now, calendar: calendar, trigger: trigger, currentAppVersion: appVersion, state: store.state,
                                      totalLoggedEvents: live.totalLoggedEvents, completedNights: live.completedNights,
                                      suppressionFlags: flags, eventDays: live.eventDays)
        guard RatingPromptGate.evaluate(input) == .eligible else { return }
        store.update { $0.recordPrompt(at: now, version: appVersion) }
        review()
        telemetry.track(.ratingPromptShown)
    }

    /// A sheet, popover or alert is presented on a foreground window.
    static func windowHasPresentation() -> Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
            .contains { $0.rootViewController?.presentedViewController != nil }
    }
}
