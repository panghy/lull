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
        /// This app has EVER seen notifications allowed on this phone (any path: the hint, onboarding, iOS Settings): gone for good.
        var granted = false
    }

    static let window: TimeInterval = 3 * 3600
    static let snooze: TimeInterval = 7 * 24 * 3600
    /// After Not now the hint is quiet for at least this long: the early re-show counts only limits missed after it (P&D).
    static let quiet: TimeInterval = 24 * 3600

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

    /// The must-wake and must-down limits that passed after `since`, up to `now`, and that really went unanswered. The server sends no
    /// must-down for a row that has its sleep, and none when the sleep ended before must-wake: a must-down counts only if no sleep had
    /// started for that row by then (no `sleepEventId`, and no logged sleep starting from an hour before the row's earliest to the limit);
    /// a must-wake only if a sleep was still running at that time.
    static func missedLimits(_ plan: PlanDTO, events: [EventDTO], since: Date, now: Date) -> [Limit] {
        let sleeps = events.filter { $0.type == EventKind.sleep && $0.deletedAt == nil }
        var out: [Limit] = []
        for r in plan.rows where r.kind == PlanKind.nap || r.kind == PlanKind.bedtime {
            if let d = r.gradient?.mustWakeBy, d > since, d <= now,
               sleeps.contains(where: { $0.startAt <= d && ($0.endAt.map { $0 > d } ?? true) }) {
                out.append(Limit(kind: .wakeBy, date: d))
            }
            if let d = r.gradient?.mustDownBy, d > since, d <= now, r.sleepEventId == nil,
               // answered: a sleep started for this row (an hour before its earliest, up to the limit), or one running at the limit
               !sleeps.contains(where: { $0.startAt <= d && ($0.startAt >= r.earliest.addingTimeInterval(-3600) || $0.endAt.map { $0 > d } ?? true) }) {
                out.append(Limit(kind: .downBy, date: d))
            }
        }
        return out.sorted { $0.date < $1.date }
    }

    /// LUL-108 r2: what else is in Home's notice stack. The hint yields to any of it: one notice card at a time.
    struct Others: Equatable {
        var decision = false, question = false, pronoun = false, doctor = false, planNote = false
        var babyNotice = false, lastError = false, billingBanner = false, freePill = false, bottleCard = false
        static let none = Others()
        var any: Bool {
            decision || question || pronoun || doctor || planNote || babyNotice || lastError || billingBanner || freePill || bottleCard
        }
    }

    /// The full card, or the one-line form.
    enum Form: Equatable { case full, compact }
    /// P&D (LUL-108 r4): chosen by the horizontal size class, never by the room, the device or the text size. Compact width (every iPhone, and
    /// an iPad in narrow Split View or Slide Over) gets the one line; regular width gets the full card.
    static func form(sizeClass: UserInterfaceSizeClass?) -> Form { sizeClass == .regular ? .full : .compact }
    /// The gap between the ring and the hint under it.
    static let gapBelowRing: Double = 12

    /// Whether the hint is really on screen (inside the scrolled page), as the page last reported; forgotten when the hint leaves, so a
    /// later decision never counts as shown off an old report.
    struct OnScreen: Equatable {
        private(set) var on = false
        var canRecord: Bool { on }
        mutating func visibility(_ v: Bool) { on = v }
        mutating func contentGone() { on = false }
    }

    static func decide(now: Date, auth: UNAuthorizationStatus, plan: PlanDTO?, state: State, onboardingSession: Bool,
                       others: Others = .none, events: [EventDTO] = [], systemPrompt: Bool = false, planFresh: Bool = true) -> Decision {
        guard !onboardingSession, !systemPrompt, !others.any, !state.granted, !isOn(auth), state.notNowCount < 2, let plan else { return .hidden }
        let upcoming = limits(plan).contains { $0 > now && $0 < now.addingTimeInterval(window) }
        guard state.notNowCount == 1 else { return upcoming ? .standard : .hidden }
        guard let last = state.lastNotNow else { return .hidden }
        if now.timeIntervalSince(last) >= snooze { return upcoming ? .standard : .hidden }
        // inside the 7 days: quiet for the first 24 h, then only the one earlier re-show, for a limit that went unanswered after that
        // while this phone had reminders off
        guard now.timeIntervalSince(last) >= quiet else { return .hidden }
        // the plan on screen may be a cached one that has not heard of the partner's sleep: no missed card until it is pulled and fresh
        guard planFresh else { return .hidden }
        let missed = missedLimits(plan, events: events, since: last.addingTimeInterval(quiet), now: now)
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
    /// A system prompt was answered in this run of the app (here, or by Home's own ask): the hint waits for the next open.
    private(set) var promptAnswered = false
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
        if was == .notDetermined, now != .notDetermined { promptAnswered = true }
        guard RemindersHint.isOn(now) else { return }
        // seen on, whichever way it got there: latched for good. Off before and on now: it was turned on in iOS Settings, so register
        if let was, !RemindersHint.isOn(was) { registerForPush() }
        if !state.granted { state.granted = true; save() }
    }

    private func grantedNow() {
        registerForPush()
        state.granted = true; save()
    }

    func turnOn() async {
        auth = await authStatus()   // the permission as it is now, not as it was when the card drew
        switch auth ?? .denied {
        case .notDetermined:
            let granted = await requestPermission()
            promptAnswered = true
            auth = await authStatus()
            if granted { grantedNow() } else { notNow() }   // a refusal at the system prompt is a Not now (same quiet period)
        case .authorized, .provisional, .ephemeral:
            grantedNow()
        default:
            openSettings()
        }
    }

    func notNow() {
        state.notNowCount += 1; state.lastNotNow = clock(); save()
    }

    /// What Turn on and Not now do, for the card and the compact sheet alike; `done` runs after (the sheet closes).
    func actions(done: @escaping () -> Void = {}) -> RemindersHintActions { RemindersHintActions(hint: self, done: done) }

    /// `systemPrompt`: Home's own ask is about to run, or ran in this launch.
    func decision(plan: PlanDTO?, events: [EventDTO] = [], onboardingSession: Bool, others: RemindersHint.Others,
                  systemPrompt: Bool = false, planFresh: Bool = true) -> RemindersHint.Decision {
        guard let auth else { return .hidden }
        return RemindersHint.decide(now: clock(), auth: auth, plan: plan, state: state, onboardingSession: onboardingSession,
                                    others: others, events: events, systemPrompt: systemPrompt || promptAnswered, planFresh: planFresh)
    }

    /// The missed-limit wording is shown for one limit only: remember which.
    func shown(_ d: RemindersHint.Decision) {
        guard case .missed(let l) = d, state.missedShownFor == nil else { return }
        state.missedShownFor = l.date; save()
    }
}

private struct RemindersHintKey: EnvironmentKey { static let defaultValue: RemindersHintModel? = nil }
extension EnvironmentValues {
    /// The hint's model when a test supplies its own (the layout harness); nil: the app's.
    var remindersHint: RemindersHintModel? {
        get { self[RemindersHintKey.self] }
        set { self[RemindersHintKey.self] = newValue }
    }
}

@MainActor struct RemindersHintActions {
    let hint: RemindersHintModel
    let done: () -> Void
    func turnOn() async { await hint.turnOn(); done() }
    func notNow() { hint.notNow(); done() }
}

extension RemindersHint {
    /// The full card reads as one element: the title and the body.
    static func fullCardLabel(title: String, body: String) -> String { "\(title). \(body)" }
    /// …with two custom actions.
    static let customActionNames = ["Turn on reminders", "Not now"]
    /// The element carries no hint: when Turn on goes to iOS Settings the action's name says so.
    static func turnOnHint(_ auth: UNAuthorizationStatus?) -> String? { nil }
    static func actionNames(_ auth: UNAuthorizationStatus?) -> [String] {
        [auth == .denied ? "Turn on reminders in Settings" : customActionNames[0], customActionNames[1]]
    }
    /// What Not now really does: the first one hides the hint for a week, the second for good.
    static func notNowHint(count: Int) -> String { count == 0 ? "Hides this reminder for a week" : "Hides this reminder" }
}

/// LUL-108: the hint under Home's ring, when nothing else is in the notice stack. The full card at regular width (the iPad), else one line
/// (bell, "Reminders are off · Turn on ›") that opens a sheet with the full text and the two buttons: by the horizontal size class, not the
/// room. Never moves the ring (the page keeps the ring where it was centred: HomeView).
struct RemindersHintCard: View {
    @Bindable var store: AppStore
    @Bindable var hint: RemindersHintModel
    /// What else is in the stack that Home alone knows (the billing banners and the free pill).
    var billingBanner = false
    var freePill = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showSheet = false
    @State private var onScreen = RemindersHint.OnScreen()

    private func record(_ d: RemindersHint.Decision) { if onScreen.canRecord { hint.shown(d) } }

    /// The "Turn on" text: the dark on-accent colour (as on the + button), not the system's light text on the yellow pill.
    static func turnOnForeground(_ p: TintPalette) -> Color { p.onAccent }

    /// The decision for this store's Home: what else shows in the stack, and whether a system prompt is about to run or just ran.
    static func decision(store: AppStore, hint: RemindersHintModel, billingBanner: Bool, freePill: Bool) -> RemindersHint.Decision {
        let others = RemindersHint.Others(
            decision: store.homeDecision(now: store.now) != nil, question: store.question.map { $0.expiresAt > store.now } == true,
            pronoun: store.shouldAskPronoun, doctor: store.doctorNotice(on: .home) != nil, planNote: store.planNotice != nil,   // LUL-110: the flagged line or the unlogged-sleep line
            babyNotice: store.babyNotice != nil, lastError: store.lastError != nil, billingBanner: billingBanner, freePill: freePill,
            bottleCard: store.bottleFollowUp(now: store.now) != nil)   // LUL-81's card is in the same stack
        // Home's own ask is pending (the launch asks once, unless this is the mock, which never asks) or ran in this launch
        let pending = !AppEnvironment.shared.isMock && hint.auth.map { store.shouldAskForNotifications(status: $0) } == true
        let prompt = pending || store.promptedThisLaunch
        return hint.decision(plan: store.plan, events: store.events, onboardingSession: store.onboardingPending || store.onboardedThisLaunch,
                             others: others, systemPrompt: prompt, planFresh: store.pulledThisForeground && !store.planNotRefreshed)
    }

    private var decision: RemindersHint.Decision { Self.decision(store: store, hint: hint, billingBanner: billingBanner, freePill: freePill) }

    private func bodyText(_ d: RemindersHint.Decision) -> String {
        if case .missed(let l) = d { return RemindersHint.missedBody(store.ref, l) }
        return RemindersHint.body(store.ref)
    }

    var body: some View {
        let d = decision
        Group {
            if d != .hidden {
                Group {
                    if RemindersHint.form(sizeClass: sizeClass) == .full {
                        RemindersHintFull(hint: hint, text: bodyText(d), stacked: typeSize.isAccessibilitySize).layoutProbe("remindersHint.full")
                    } else {
                        compact.layoutProbe("remindersHint.compact")
                    }
                }
                // the missed wording counts as shown only once it is really on screen: inside the scrolled page, as the page reports it
                .onScrollVisibilityChange(threshold: 0.5) { onScreen.visibility($0); record(d) }
                .onAppear { record(d) }
                // also when the content leaves with no decision change seen (a Group with nothing in it runs no modifiers of its own)
                .onDisappear { onScreen.contentGone() }
                .sheet(isPresented: $showSheet) {
                    RemindersHintSheet(hint: hint, text: bodyText(d)) { showSheet = false }
                }
            }
        }
        // the card's own state outlives its content: what it knew of the screen goes with the content
        .onChange(of: d) { _, new in if new == .hidden { onScreen.contentGone() } else { record(new) } }
    }

    /// One line, sand, tappable: opens the sheet.
    private var compact: some View {
        Button { showSheet = true } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "bell.fill").accessibilityHidden(true)
                Text("Reminders are off · Turn on ›").fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            }
            .font(Theme.ui(14, weight: .medium)).foregroundStyle(Theme.sand)
            .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reminders are off").accessibilityHint("Opens reminder options").accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("remindersHint")
    }
}

/// The Turn on and Not now buttons, as the card and the sheet draw them.
private struct RemindersHintButtons: View {
    let actions: RemindersHintActions
    let stacked: Bool
    let idPrefix: String
    /// The sheet's buttons span the width, stacked, as in our other sheets.
    var fullWidth = false
    var body: some View {
        let turnOn = Button { Task { await actions.turnOn() } } label: {
            Text("Turn on").font(Theme.ui(15, weight: .semibold)).foregroundStyle(RemindersHintCard.turnOnForeground(TintState.shared.palette))
                .padding(.horizontal, 18).frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44).background(Capsule().fill(Theme.accent))
        }
        .buttonStyle(.plain).accessibilityLabel(RemindersHint.actionNames(actions.hint.auth)[0]).accessibilityIdentifier("\(idPrefix).turnOn")
        let notNow = Button("Not now") { actions.notNow() }
            .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.sand)
            .padding(.horizontal, 18).frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44).background(Capsule().stroke(Theme.sand.opacity(0.6)))
            .buttonStyle(.plain).accessibilityLabel("Not now").accessibilityHint(RemindersHint.notNowHint(count: actions.hint.state.notNowCount))
            .accessibilityIdentifier("\(idPrefix).notNow")
        if fullWidth {
            VStack(spacing: 10) { turnOn; notNow }
        } else if stacked {
            VStack(alignment: .leading, spacing: 8) { turnOn; notNow }
        } else {
            HStack(spacing: 10) { turnOn; notNow }
        }
    }
}

/// The full card: one VoiceOver element (title and body) with two actions; the buttons are for the eye and the finger.
/// The visuals are hidden from accessibility and the element is a clear layer over them (r4, S4): on the iPad `.ignore` on the container
/// still listed the bell, both texts and both buttons under the card, and hiding the children one by one did not remove them either.
private struct RemindersHintFull: View {
    let hint: RemindersHintModel
    let text: String
    let stacked: Bool
    var body: some View {
        let actions = hint.actions()
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bell.fill").foregroundStyle(Theme.sand)
                VStack(alignment: .leading, spacing: 2) {
                    Text(RemindersHint.title()).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.sand)
                    Text(text).font(Theme.ui(14)).foregroundStyle(Theme.sand).fixedSize(horizontal: false, vertical: true)
                }
            }
            RemindersHintButtons(actions: actions, stacked: stacked, idPrefix: "remindersHint")
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line))
        .accessibilityHidden(true)
        .overlay {
            Color.clear.allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(RemindersHint.fullCardLabel(title: RemindersHint.title(), body: text)).accessibilityAddTraits(.isButton)
                .accessibilityAction { Task { await actions.turnOn() } }   // the default activation is Turn on
                .accessibilityAction(named: RemindersHint.actionNames(hint.auth)[0]) { Task { await actions.turnOn() } }
                .accessibilityAction(named: RemindersHint.actionNames(hint.auth)[1]) { actions.notNow() }
                .accessibilityIdentifier("remindersHint")
        }
    }
}

/// The compact line's sheet: the full text and the same two buttons, which do what the card's do and then close it.
struct RemindersHintSheet: View {
    let hint: RemindersHintModel
    let text: String
    let close: () -> Void
    @State private var contentHeight: CGFloat = 0
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "bell.fill").foregroundStyle(Theme.sand).accessibilityHidden(true)
                    Text(RemindersHint.title()).font(Theme.ui(20, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                }
                Text(text).font(Theme.ui(16)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("remindersHint.sheet.text")
                RemindersHintButtons(actions: hint.actions(done: close), stacked: true, idPrefix: "remindersHint.sheet", fullWidth: true)
            }
            .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        // sized to its content (it grows with the text size, and scrolls when even the large detent is not enough)
        .presentationDetents(contentHeight > 0 ? [.height(contentHeight + 12), .large] : [.medium, .large]).presentationBackground(Theme.bg)
    }
}
